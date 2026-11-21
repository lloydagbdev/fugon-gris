//! A gallery of the small tools: a line edit, a popup menu and a drag, with the text clipped to
//! the rectangles that hold it.
const std = @import("std");
const gris = @import("gris");

const field_h: f32 = 40;
const field_pad: f32 = 12;
const button_w: f32 = 110;
const button_h: f32 = 32;
const card_w: f32 = 190;
const card_h: f32 = 96;
const menu_metrics: gris.MenuMetrics = .{ .item_h = 30, .sep_h = 8, .width = 210 };

const App = struct {
    edit: gris.LineEdit = .{},
    edit_focused: bool = true,
    menu: gris.Menu = .{},
    drag: gris.Drag(void) = .{},
    card_pos: gris.Point = .{ .x = 48, .y = 220 },
    drag_from: gris.Point = .{ .x = 0, .y = 0 },
    last: []const u8 = "nothing chosen",

    pub fn input(app: *App, cx: *gris.Context, ev: gris.Input) void {
        switch (ev) {
            .key => |k| app.key(cx, k),
            .text => |cp| app.text(cx, cp),
            .button => |b| {
                if (b.button == .left and b.pressed) app.press(cx, b.x, b.y, b.mods);
            },
            else => {},
        }
    }

    pub fn update(app: *App, cx: *gris.Context) void {
        const bounds = gris.Rect{ .w = cx.width, .h = cx.height };
        if (app.menu.is_open and cx.pointer.moved) {
            app.menu.hover(menu_metrics, bounds, .{ .x = cx.pointer.x, .y = cx.pointer.y });
            cx.requestRedraw();
        }
        switch (app.drag.step(cx.pointer, 4)) {
            .held, .dragging => app.followDrag(cx),
            .dropped => app.followDrag(cx),
            .cancelled, .idle => {},
        }
        if (!app.drag.active()) clampCard(&app.card_pos, bounds);
    }

    pub fn draw(app: *const App, g: *const gris.Frame, c: *gris.Canvas) void {
        const t = g.theme;
        c.rect(g.body, .{ .fill = t.background });

        const field = fieldRect(g.body);
        const button = buttonRect(g.body);
        const card = cardRect(app);
        const footer = g.body.pad(32, 0, 32, 24).placed(g.body.w - 64, 24, .start, .end);

        app.drawField(g, c, field);
        app.drawButton(g, c, button);
        app.drawCard(g, c, card);
        app.drawStatus(g, c, footer);

        if (app.menu.is_open) app.drawMenu(g, c);
    }

    fn key(app: *App, cx: *gris.Context, k: gris.KeyEvent) void {
        if (k.action == .release) return;
        if (app.menu.is_open) {
            switch (k.key) {
                .up => app.menu.move(-1),
                .down => app.menu.move(1),
                .enter => if (app.menu.activate()) |id| app.choose(cx, id),
                .escape => app.menu.hide(),
                else => {},
            }
            cx.requestRedraw();
            return;
        }
        if (k.key == .escape) {
            cx.quit();
            return;
        }
        if (!app.edit_focused) return;
        switch (k.key) {
            .backspace => app.edit.backspace(),
            .delete => app.edit.delete(),
            .left => app.edit.left(k.mods.shift),
            .right => app.edit.right(k.mods.shift),
            .home => app.edit.home(k.mods.shift),
            .end => app.edit.end(k.mods.shift),
            else => return,
        }
        cx.requestRedraw();
    }

    fn text(app: *App, cx: *gris.Context, cp: u21) void {
        if (!app.edit_focused or app.menu.is_open) return;
        var buf: [4]u8 = undefined;
        const len: usize = std.unicode.utf8Encode(cp, &buf) catch return;
        _ = app.edit.insert(buf[0..len]);
        cx.requestRedraw();
    }

    fn press(app: *App, cx: *gris.Context, x: f32, y: f32, mods: gris.Mods) void {
        const bounds = gris.Rect{ .w = cx.width, .h = cx.height };
        const p: gris.Point = .{ .x = x, .y = y };

        if (app.menu.is_open) {
            switch (app.menu.click(menu_metrics, bounds, p)) {
                .chosen => |id| app.choose(cx, id),
                .inside, .outside => {},
            }
            cx.requestRedraw();
            return;
        }
        if (buttonRect(bounds).contains(x, y)) {
            const button = buttonRect(bounds);
            app.menu.show(.{ .x = button.x, .y = button.bottom() + 4 });
            app.edit_focused = false;
            cx.requestRedraw();
            return;
        }
        const field = fieldRect(bounds);
        if (field.contains(x, y)) {
            app.edit_focused = true;
            const text_x = field.x + field_pad;
            const byte = byteAtX(cx.fonts().sans, app.edit.text(), x - text_x);
            app.edit.moveTo(byte, mods.shift);
            cx.requestRedraw();
            return;
        }
        if (cardRect(app).contains(x, y)) {
            app.drag.begin({});
            app.drag_from = app.card_pos;
            app.edit_focused = false;
            cx.requestRedraw();
            return;
        }
        app.edit_focused = false;
    }

    fn choose(app: *App, cx: *gris.Context, id: u32) void {
        if (id == 4) {
            cx.quit();
            return;
        }
        for (app.menu.items[0..app.menu.len]) |item| {
            if (item.id == id) {
                app.last = item.label;
                return;
            }
        }
    }

    fn followDrag(app: *App, cx: *gris.Context) void {
        const d = gris.Drag(void).delta(cx.pointer);
        app.card_pos = .{ .x = app.drag_from.x + d.x, .y = app.drag_from.y + d.y };
        clampCard(&app.card_pos, gris.Rect{ .w = cx.width, .h = cx.height });
        cx.requestRedraw();
    }

    fn drawField(app: *const App, g: *const gris.Frame, c: *gris.Canvas, r: gris.Rect) void {
        const t = g.theme;
        const font = g.fonts.sans;
        const value = app.edit.text();
        const text_x = r.x + field_pad;
        const baseline = font.baselineIn(r, .center);

        c.rect(r, .{
            .fill = t.field,
            .stroke = if (app.edit_focused) t.border_focus else t.border,
            .radius = 6,
        });

        c.pushClip(r);
        if (app.edit.hasSel()) {
            const lo = @min(app.edit.anchor, app.edit.caret);
            const hi = @max(app.edit.anchor, app.edit.caret);
            const x0 = text_x + font.measure(value[0..lo]);
            const x1 = text_x + font.measure(value[0..hi]);
            c.rect(.{ .x = x0, .y = r.y + 6, .w = x1 - x0, .h = r.h - 12 }, .{
                .fill = t.selection,
                .radius = 2,
            });
        }
        if (value.len == 0 and !app.edit_focused) {
            c.textAt(font, "type a name", text_x, baseline, t.text_dim);
        } else {
            c.textAt(font, value, text_x, baseline, t.text);
        }
        if (app.edit_focused) {
            const caret_x = text_x + font.measure(value[0..app.edit.caret]);
            c.line(
                .{ .x = caret_x, .y = r.y + 8 },
                .{ .x = caret_x, .y = r.bottom() - 8 },
                1,
                t.accent,
            );
        }
        c.popClip();
    }

    fn drawButton(app: *const App, g: *const gris.Frame, c: *gris.Canvas, r: gris.Rect) void {
        const t = g.theme;
        const hot = r.contains(g.pointer.x, g.pointer.y) or app.menu.is_open;
        c.rect(r, .{
            .fill = if (hot) t.panel_hover else t.panel,
            .stroke = if (app.menu.is_open) t.border_focus else t.border,
            .radius = 6,
        });
        c.pushClip(r);
        c.textIn(g.fonts.sans, "Menu", r, .{ .h = .center, .v = .center }, t.text);
        c.popClip();
    }

    fn drawCard(app: *const App, g: *const gris.Frame, c: *gris.Canvas, r: gris.Rect) void {
        const t = g.theme;
        const active = app.drag.active();
        c.rect(r, .{
            .fill = if (active) t.panel_hover else t.panel,
            .stroke = if (active) t.accent else t.border,
            .radius = 10,
        });

        var stack = r.inset(16);
        const title = stack.takeTop(24);
        stack.skipTop(4);
        const hint = stack.takeTop(20);

        c.pushClip(r);
        c.textIn(g.fonts.sans, "Drag me", title, .{ .h = .start, .v = .center }, t.text);
        c.textIn(g.fonts.sans, "gris.Drag", hint, .{ .h = .start, .v = .center }, t.text_dim);
        c.popClip();
    }

    fn drawStatus(app: *const App, g: *const gris.Frame, c: *gris.Canvas, r: gris.Rect) void {
        var buf: [128]u8 = undefined;
        const line = std.fmt.bufPrint(&buf, "last: {s}", .{app.last}) catch "";
        c.pushClip(r);
        c.textIn(g.fonts.sans, line, r, .{ .h = .start, .v = .center }, g.theme.text_dim);
        c.popClip();
    }

    fn drawMenu(app: *const App, g: *const gris.Frame, c: *gris.Canvas) void {
        const t = g.theme;
        const popup = app.menu.placement(menu_metrics, g.body);
        c.rect(popup, .{ .fill = t.panel, .stroke = t.border, .radius = 8 });

        c.pushClip(popup);
        for (app.menu.items[0..app.menu.len], 0..) |item, i| {
            const r = app.menu.itemRect(menu_metrics, g.body, i);
            if (item.separator) {
                c.line(
                    .{ .x = r.x + 12, .y = r.y + r.h / 2 },
                    .{ .x = r.right() - 12, .y = r.y + r.h / 2 },
                    1,
                    t.border_subtle,
                );
                continue;
            }
            if (app.menu.selected == i) {
                c.rect(r.insetXY(4, 2), .{ .fill = t.selection, .radius = 4 });
            }
            const ink = if (item.enabled) t.text else t.text_dim;
            const inner = r.pad(12, 0, 12, 0);
            c.textIn(g.fonts.sans, item.label, inner, .{ .h = .start, .v = .center }, ink);
            if (item.hint.len != 0) {
                c.textIn(g.fonts.sans, item.hint, inner, .{ .h = .end, .v = .center }, t.text_dim);
            }
        }
        c.popClip();
    }
};

fn fieldRect(bounds: gris.Rect) gris.Rect {
    const inner = bounds.inset(32);
    return inner.placed(inner.w, field_h, .start, .start);
}

fn buttonRect(bounds: gris.Rect) gris.Rect {
    const field = fieldRect(bounds);
    return field.placed(button_w, button_h, .start, .start).offset(0, field.h + 16);
}

fn cardRect(app: *const App) gris.Rect {
    return .{ .x = app.card_pos.x, .y = app.card_pos.y, .w = card_w, .h = card_h };
}

fn clampCard(pos: *gris.Point, bounds: gris.Rect) void {
    const margin: f32 = 16;
    const lo_x = bounds.x + margin;
    const lo_y = bounds.y + margin;
    const hi_x = @max(lo_x, bounds.right() - card_w - margin);
    const hi_y = @max(lo_y, bounds.bottom() - card_h - margin);
    pos.x = std.math.clamp(pos.x, lo_x, hi_x);
    pos.y = std.math.clamp(pos.y, lo_y, hi_y);
}

fn byteAtX(font: *gris.Font, text: []const u8, x: f32) usize {
    var best: usize = 0;
    var best_d: f32 = @abs(x);
    var i: usize = 0;
    while (i <= text.len) : (i += 1) {
        if (i < text.len and text[i] & 0xc0 == 0x80) continue;
        const d = @abs(font.measure(text[0..i]) - x);
        if (d < best_d) {
            best_d = d;
            best = i;
        }
    }
    return best;
}

/// Runs the tools gallery.
pub fn main(init: std.process.Init) !void {
    var app: App = .{};
    _ = app.menu.add(.{ .id = 1, .label = "Open", .hint = "Ctrl+O" });
    _ = app.menu.add(.{ .id = 2, .label = "Rename", .hint = "F2" });
    _ = app.menu.add(.{ .id = 3, .label = "Delete", .enabled = false, .hint = "Del" });
    _ = app.menu.addSeparator();
    _ = app.menu.add(.{ .id = 4, .label = "Quit", .hint = "Esc" });

    try gris.run(App, &app, init, .{
        .title = "gallery",
        .width = 760,
        .height = 520,
        .max_frames = gris.debug.framesArg(init.minimal.args, init.gpa),
    });
}

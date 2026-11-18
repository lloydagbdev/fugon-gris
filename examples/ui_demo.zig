//! A prototype in a page: counter, hover buttons, a scroll list, a card grid. `zig build run-ui-demo`.
const std = @import("std");
const ui = @import("ui");

const bg = ui.Color.rgb(24, 26, 32);
const panel = ui.Color.rgb(36, 39, 48);
const accent = ui.Color.rgb(90, 140, 255);
const accent_hover = ui.Color.rgb(120, 165, 255);
const text_dim = ui.Color.rgb(150, 155, 170);

/// Rows in the virtualized list; only the visible ones are built each frame.
const vlist_rows: usize = 100_000;
const vlist_row_height: f32 = 24;

const Demo = struct {
    count: i32 = 0,
    clicks: u32 = 0,
    checked: bool = false,
    /// Rows `virtualList` built in the frame that is being rendered (reset at the top of `render`).
    rows_built: usize = 0,
    name: ui.widgets.TextField,

    fn inc(d: *Demo, _: ui.hit.Interaction) void {
        d.count += 1;
        d.clicks += 1;
    }
    fn dec(d: *Demo, _: ui.hit.Interaction) void {
        d.count -= 1;
        d.clicks += 1;
    }

    fn button(cx: *ui.app.Cx, label: []const u8) *ui.element.Element {
        return cx.div().px(14).py(8).bg(accent).rounded(6).itemsCenter()
            .hover(.{ .bg = accent_hover }).active(.{ .bg = ui.Color.rgb(60, 105, 220) })
            .child(cx.text(label).textColor(ui.Color.rgb(255, 255, 255)));
    }

    fn card(cx: *ui.app.Cx, n: usize) *ui.element.Element {
        return cx.div().w(120).h(80).bg(panel).rounded(8).border(1, ui.Color.rgb(60, 64, 78))
            .hover(.{ .border_color = accent }).p(10).flexCol().gap(4)
            .child(cx.print("Card {d}", .{n + 1}))
            .child(cx.text("hover me").textColor(text_dim));
    }

    /// One row of the virtualized list (only the visible ones are built, so this running is the measure of the win).
    fn vrow(d: *Demo, cx: *ui.app.Cx, i: usize) *ui.element.Element {
        d.rows_built += 1;
        return cx.div().flexRow().itemsCenter().px(8).rounded(4)
            .hover(.{ .bg = ui.Color.rgb(52, 56, 70) })
            .child(cx.print("Row {d} of {d}", .{ i + 1, vlist_rows }));
    }

    fn render(d: *Demo, cx: *ui.app.Cx) *ui.element.Element {
        const list = cx.div().flexCol().h(160).w(260).bg(panel).rounded(8).p(6).gap(2).scrollable().withKey("list");
        for (0..30) |i| {
            _ = list.child(cx.div().px(8).py(4).rounded(4).hover(.{ .bg = ui.Color.rgb(52, 56, 70) }).noShrink()
                .child(cx.print("Row {d}: scroll with the wheel", .{i + 1})));
        }
        const cards = cx.div().wrap().gap(10).w(420);
        for (0..6) |i| _ = cards.child(card(cx, i));

        // The virtualized list: 100000 rows, of which the visible ones (plus overscan) are built. Its header reports the
        // count for this frame, so it is built after the list itself.
        d.rows_built = 0;
        const vlist = ui.widgets.virtualList(cx, "vlist", .{
            .count = vlist_rows,
            .row_height = vlist_row_height,
            .height = 240,
        }, Demo, d, vrow).w(320);
        const vheader = cx.print("virtualized list: {d} rows of {d} px, {d} built in the last frame", .{
            vlist_rows, vlist_row_height, d.rows_built,
        });
        const vsection = cx.div().w(420).flexCol().gap(6).itemsStart()
            .child(vheader.textColor(text_dim))
            .child(vlist.bg(panel).rounded(8).border(1, ui.Color.rgb(60, 64, 78)));

        return cx.div().flexCol().wFull().hFull().bg(bg).p(24).gap(16)
            .child(cx.text("ui prototype").textColor(accent))
            .child(cx.div().gap(10).itemsCenter()
                .child(button(cx, "-").onClick(Demo, d, dec))
                .child(cx.print("count: {d}  (clicks: {d})", .{ d.count, d.clicks }))
                .child(button(cx, "+").onClick(Demo, d, inc)))
            .child(cx.div().gap(12).itemsCenter()
                .child(ui.widgets.checkbox(cx, "option", &d.checked))
                .child(ui.widgets.input(cx, &d.name, "name").w(220))
                .child(cx.print("checked: {}  name: {s}", .{ d.checked, d.name.text() })))
            .child(extras(d, cx))
            .child(cx.div().gap(24).itemsStart().child(list).child(cards))
            .child(vsection);
    }

    /// Shows what the checkbox above controls: display none, justify, an absolutely placed badge, a clipped box.
    fn extras(d: *Demo, cx: *ui.app.Cx) *ui.element.Element {
        const detail = cx.div().p(8).bg(panel).rounded(6).child(cx.text("shown while the checkbox is on"));
        if (!d.checked) _ = detail.hidden();
        const badge = cx.div().absolute(.{ .top = -6, .right = -6 }).px(6).bg(accent).rounded(8)
            .child(cx.text("new").textColor(ui.Color.rgb(255, 255, 255)));
        return cx.div().w(420).gap(10).itemsCenter().justify(.space_between)
            .child(detail)
            .child(cx.div().w(90).h(30).bg(panel).rounded(6).child(badge))
            .child(cx.div().w(80).h(30).clip().bg(panel).rounded(6).child(cx.text("clipped: this text is long").noShrink()));
    }
};

pub fn main(init: std.process.Init) !void {
    var demo: Demo = .{ .name = ui.widgets.TextField.init(init.gpa) };
    defer demo.name.deinit();
    try ui.app.App.run(init.gpa, init.io, .{ .title = "ui demo", .font_family = "monospace", .font_size = 16 }, ui.app.Root.of(Demo, &demo, Demo.render));
}

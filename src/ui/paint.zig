//! Painting a `Built` tree through a `Painter`: a small interface the real gris canvas and a test recorder both implement.
//!
//! EXPERIMENTAL (see docs/ui-design.md).
//!
//! ## Rules
//! - Nodes are visited in tree (pre-)order, except that `position = .absolute` children are painted after their in-flow siblings
//!   (and their subtrees), so they sit on top.
//! - A node with a background or a border makes one `rect` call, in root coordinates with scroll offsets applied (`Built.absoluteRect`):
//!   `fill` from the look's `bg`, `stroke` from `border_color` when the element has a border width (the top border's width is used for all sides),
//!   `radius` from the look. Nothing is drawn when there is neither.
//! - A text node draws each of its lines with one `text` call: the slice of the content, the pen on the baseline at
//!   x = left edge + padding + border, y = top + padding + border + line index * line_height + ascent, in the node's inherited text colour.
//! - `overflow` other than visible wraps the children in `pushClip(padding box)` / `popClip()`: the border box inset by the border.
//!   Pushes and pops are always balanced.
//! - The look comes from `Built.lookOf` with the given `hit.State` (so hover and pressed styles apply).
//! - Never panics; a recorder that cannot allocate drops the command.
const std = @import("std");
const gris = @import("gris");
const element = @import("element.zig");
const hit = @import("hit.zig");

pub const Rect = gris.Rect;
pub const Point = gris.Point;
pub const Color = gris.Color;

pub const VTable = struct {
    rect: *const fn (ctx: ?*anyopaque, r: Rect, style: gris.RectStyle) void,
    /// `baseline` is where the pen starts. `spec.font` may be null (tests).
    text: *const fn (ctx: ?*anyopaque, spec: element.TextSpec, s: []const u8, baseline: Point, color: Color) void,
    push_clip: *const fn (ctx: ?*anyopaque, r: Rect) void,
    pop_clip: *const fn (ctx: ?*anyopaque) void,
};

pub const Painter = struct {
    ctx: ?*anyopaque,
    vtable: *const VTable,
};

/// Paints `built` through `painter`.
pub fn paint(built: *const element.Built, st: *const hit.State, painter: Painter) void {
    _ = built;
    _ = st;
    _ = painter;
    @panic("TODO");
}

/// Draws on a gris canvas. Not covered by unit tests (it needs a window and a GPU): `examples` exercise it.
pub const GrisPainter = struct {
    canvas: *gris.Canvas,

    pub fn painter(g: *GrisPainter) Painter {
        return .{ .ctx = g, .vtable = &vtable };
    }

    const vtable: VTable = .{ .rect = rect, .text = text, .push_clip = pushClip, .pop_clip = popClip };

    fn self(ctx: ?*anyopaque) *GrisPainter {
        return @ptrCast(@alignCast(ctx.?));
    }
    fn rect(ctx: ?*anyopaque, r: Rect, style: gris.RectStyle) void {
        self(ctx).canvas.rect(r, style);
    }
    fn text(ctx: ?*anyopaque, spec: element.TextSpec, s: []const u8, baseline: Point, color: Color) void {
        const font = spec.font orelse return;
        _ = self(ctx).canvas.text(font, s, baseline, color);
    }
    fn pushClip(ctx: ?*anyopaque, r: Rect) void {
        const c = self(ctx).canvas;
        c.save();
        c.clip(r);
    }
    fn popClip(ctx: ?*anyopaque) void {
        self(ctx).canvas.restore();
    }
};

pub const Command = union(enum) {
    rect: struct { r: Rect, style: gris.RectStyle },
    /// `s` is owned by the recorder.
    text: struct { s: []const u8, at: Point, color: Color },
    push_clip: Rect,
    pop_clip,
};

/// Records what is painted, for tests (and for tools that want to inspect a frame).
pub const Recorder = struct {
    gpa: std.mem.Allocator,
    cmds: std.ArrayList(Command) = .empty,

    pub fn init(gpa: std.mem.Allocator) Recorder {
        return .{ .gpa = gpa };
    }
    pub fn deinit(r: *Recorder) void {
        _ = r;
        @panic("TODO");
    }
    pub fn painter(r: *Recorder) Painter {
        return .{ .ctx = r, .vtable = &vtable };
    }

    const vtable: VTable = .{ .rect = rect, .text = text, .push_clip = pushClip, .pop_clip = popClip };

    fn self(ctx: ?*anyopaque) *Recorder {
        return @ptrCast(@alignCast(ctx.?));
    }
    fn rect(ctx: ?*anyopaque, r: Rect, style: gris.RectStyle) void {
        _ = ctx;
        _ = r;
        _ = style;
        @panic("TODO");
    }
    fn text(ctx: ?*anyopaque, spec: element.TextSpec, s: []const u8, baseline: Point, color: Color) void {
        _ = ctx;
        _ = spec;
        _ = s;
        _ = baseline;
        _ = color;
        @panic("TODO");
    }
    fn pushClip(ctx: ?*anyopaque, r: Rect) void {
        _ = ctx;
        _ = r;
        @panic("TODO");
    }
    fn popClip(ctx: ?*anyopaque) void {
        _ = ctx;
        @panic("TODO");
    }
};

// ---------------------------------------------------------------------------------------------------------------------
// Tests: the specification.

const testing = std.testing;
const eps = 0.01;

fn fakeWidth(_: ?*anyopaque, s: []const u8) f32 {
    return @as(f32, @floatFromInt(std.unicode.utf8CountCodepoints(s) catch s.len)) * 10;
}
const fake_spec: element.TextSpec = .{ .measurer = .{ .width = fakeWidth }, .line_height = 20, .ascent = 15 };
const red: Color = .{ .r = 255, .g = 0, .b = 0 };
const green: Color = .{ .r = 0, .g = 255, .b = 0 };
const blue: Color = .{ .r = 0, .g = 0, .b = 255 };

const Fx = struct {
    arena: std.heap.ArenaAllocator,
    ctx: element.Ctx,
    built: element.Built,
    scroll: element.ScrollState,
    rec: Recorder,
    st: hit.State = .{},

    fn init() !*Fx {
        const f = try testing.allocator.create(Fx);
        f.* = .{
            .arena = std.heap.ArenaAllocator.init(testing.allocator),
            .ctx = undefined,
            .built = element.Built.init(testing.allocator),
            .scroll = element.ScrollState.init(testing.allocator),
            .rec = Recorder.init(testing.allocator),
        };
        f.ctx = element.Ctx.init(f.arena.allocator(), fake_spec);
        return f;
    }
    fn deinit(f: *Fx) void {
        f.rec.deinit();
        f.scroll.deinit();
        f.built.deinit();
        f.arena.deinit();
        testing.allocator.destroy(f);
    }
    fn run(f: *Fx, root: *element.Element, w: f32, h: f32) ![]const Command {
        try f.built.build(root, .{ .w = w, .h = h }, &f.scroll);
        paint(&f.built, &f.st, f.rec.painter());
        return f.rec.cmds.items;
    }
};

fn expectRectCmd(c: Command, x: f32, y: f32, w: f32, h: f32) !void {
    try testing.expectApproxEqAbs(x, c.rect.r.x, eps);
    try testing.expectApproxEqAbs(y, c.rect.r.y, eps);
    try testing.expectApproxEqAbs(w, c.rect.r.w, eps);
    try testing.expectApproxEqAbs(h, c.rect.r.h, eps);
}

test "an element without a look draws nothing" {
    var f = try Fx.init();
    defer f.deinit();
    const cmds = try f.run(f.ctx.div().child(f.ctx.div()), 100, 100);
    try testing.expectEqual(@as(usize, 0), cmds.len);
}

test "a background is one rect call with the radius" {
    var f = try Fx.init();
    defer f.deinit();
    const cmds = try f.run(f.ctx.div().size(100, 50).bg(red).rounded(4), 300, 300);
    try testing.expectEqual(@as(usize, 1), cmds.len);
    try expectRectCmd(cmds[0], 0, 0, 100, 50);
    try testing.expect(std.meta.eql(cmds[0].rect.style.fill.?, red));
    try testing.expect(cmds[0].rect.style.stroke == null);
    try testing.expectEqual(@as(f32, 4), cmds[0].rect.style.radius);
}

test "a border is a stroke with its width, alone or with a fill" {
    var f = try Fx.init();
    defer f.deinit();
    const cmds = try f.run(f.ctx.div().size(100, 50).border(2, blue), 300, 300);
    try testing.expectEqual(@as(usize, 1), cmds.len);
    try testing.expect(cmds[0].rect.style.fill == null);
    try testing.expect(std.meta.eql(cmds[0].rect.style.stroke.?, blue));
    try testing.expectEqual(@as(f32, 2), cmds[0].rect.style.stroke_width);
}

test "parents are painted before children, children where layout put them" {
    var f = try Fx.init();
    defer f.deinit();
    const root = f.ctx.div().itemsStart().size(200, 100).p(10).bg(red)
        .child(f.ctx.div().size(50, 20).bg(green));
    const cmds = try f.run(root, 300, 300);
    try testing.expectEqual(@as(usize, 2), cmds.len);
    try expectRectCmd(cmds[0], 0, 0, 200, 100);
    try expectRectCmd(cmds[1], 10, 10, 50, 20);
}

test "text: one call per line, on the baseline, inside padding and border" {
    var f = try Fx.init();
    defer f.deinit();
    const root = f.ctx.div().flexCol().itemsStart().w(100).p(5)
        .child(f.ctx.text("hello world"));
    const cmds = try f.run(root, 300, 300);
    try testing.expectEqual(@as(usize, 2), cmds.len);
    try testing.expectEqualStrings("hello", cmds[0].text.s);
    try testing.expectEqualStrings("world", cmds[1].text.s);
    try testing.expectApproxEqAbs(@as(f32, 5), cmds[0].text.at.x, eps);
    try testing.expectApproxEqAbs(@as(f32, 20), cmds[0].text.at.y, eps);
    try testing.expectApproxEqAbs(@as(f32, 40), cmds[1].text.at.y, eps);
    try testing.expect(std.meta.eql(cmds[0].text.color, f.ctx.default_text_color));
}

test "text colour is the inherited one" {
    var f = try Fx.init();
    defer f.deinit();
    const root = f.ctx.div().itemsStart().textColor(green).child(f.ctx.text("hi"));
    const cmds = try f.run(root, 300, 300);
    try testing.expectEqual(@as(usize, 1), cmds.len);
    try testing.expect(std.meta.eql(cmds[0].text.color, green));
}

test "the hover look is used while hovered" {
    var f = try Fx.init();
    defer f.deinit();
    const root = f.ctx.div().flexCol()
        .child(f.ctx.div().h(50).bg(red).hover(.{ .bg = green }).onClick(u8, @constCast(&@as(u8, 0)), noop));
    try f.built.build(root, .{ .w = 100, .h = 100 }, &f.scroll);
    var out: std.ArrayList(hit.Interaction) = .empty;
    defer out.deinit(testing.allocator);
    paint(&f.built, &f.st, f.rec.painter());
    try testing.expect(std.meta.eql(f.rec.cmds.items[0].rect.style.fill.?, red));
    try f.st.pointerAt(testing.allocator, &f.built.scene, .{ .x = 5, .y = 5 }, &out);
    f.rec.cmds.clearRetainingCapacity();
    paint(&f.built, &f.st, f.rec.painter());
    try testing.expect(std.meta.eql(f.rec.cmds.items[0].rect.style.fill.?, green));
}

fn noop(_: *u8, _: hit.Interaction) void {}

test "clip wraps the children in a balanced push and pop of the padding box" {
    var f = try Fx.init();
    defer f.deinit();
    const root = f.ctx.div().itemsStart().size(50, 50).border(2, blue).clip()
        .child(f.ctx.div().size(100, 100).noShrink().bg(red));
    const cmds = try f.run(root, 300, 300);
    try testing.expectEqual(@as(usize, 4), cmds.len);
    try testing.expect(cmds[0] == .rect); // the border
    try testing.expect(cmds[1] == .push_clip);
    try testing.expectApproxEqAbs(@as(f32, 2), cmds[1].push_clip.x, eps);
    try testing.expectApproxEqAbs(@as(f32, 46), cmds[1].push_clip.w, eps);
    try testing.expect(cmds[2] == .rect);
    try testing.expect(cmds[3] == .pop_clip);
}

test "a scrolled child is painted at its scrolled position" {
    var f = try Fx.init();
    defer f.deinit();
    try f.scroll.set("k", .{ .x = 0, .y = 20 });
    const root = f.ctx.div().flexCol().h(50).scrollable().withKey("k")
        .child(f.ctx.div().h(100).noShrink().bg(red));
    const cmds = try f.run(root, 80, 300);
    try testing.expectEqual(@as(usize, 3), cmds.len);
    try expectRectCmd(cmds[1], 0, -20, 80, 100);
}

test "display none paints nothing, subtree included" {
    var f = try Fx.init();
    defer f.deinit();
    const cmds = try f.run(f.ctx.div().child(f.ctx.div().size(10, 10).bg(red).hidden().child(f.ctx.text("x"))), 100, 100);
    try testing.expectEqual(@as(usize, 0), cmds.len);
}

test "absolute children are painted after the in-flow siblings" {
    var f = try Fx.init();
    defer f.deinit();
    const root = f.ctx.div().size(100, 100).itemsStart()
        .child(f.ctx.div().size(10, 10).bg(red).absolute(.{ .left = 0, .top = 0 }))
        .child(f.ctx.div().size(20, 20).bg(green));
    const cmds = try f.run(root, 300, 300);
    try testing.expectEqual(@as(usize, 2), cmds.len);
    try testing.expect(std.meta.eql(cmds[0].rect.style.fill.?, green));
    try testing.expect(std.meta.eql(cmds[1].rect.style.fill.?, red));
}

test "a recorder that cannot allocate drops commands without crashing" {
    var failing = std.testing.FailingAllocator.init(testing.allocator, .{ .fail_index = 1 });
    var f = try Fx.init();
    defer f.deinit();
    f.rec.deinit();
    f.rec = Recorder.init(failing.allocator());
    const root = f.ctx.div().itemsStart().child(f.ctx.div().size(10, 10).bg(red)).child(f.ctx.text("hello"));
    try f.built.build(root, .{ .w = 100, .h = 100 }, &f.scroll);
    paint(&f.built, &f.st, f.rec.painter());
}

test "any tree: clips stay balanced, no panic (randomized; set replay_seed to replay)" {
    const replay_seed: ?u64 = null;
    const seed: u64 = replay_seed orelse @as(u64, std.testing.random_seed);
    std.debug.print("paint fuzz seed: {d}\n", .{seed});
    var prng = std.Random.DefaultPrng.init(seed);
    const rnd = prng.random();
    for (0..100) |_| {
        var f = try Fx.init();
        defer f.deinit();
        var nodes: [16]*element.Element = undefined;
        nodes[0] = f.ctx.div().bg(red);
        for (1..nodes.len) |i| {
            const e = if (rnd.uintLessThan(u8, 3) == 0) f.ctx.text("wrap these words\nplease") else f.ctx.div();
            _ = e.w(rnd.float(f32) * 80).p(rnd.float(f32) * 4).bg(green);
            if (rnd.uintLessThan(u8, 4) == 0) _ = e.clip();
            if (rnd.uintLessThan(u8, 6) == 0) _ = e.hidden();
            if (rnd.uintLessThan(u8, 6) == 0) _ = e.absolute(.{ .left = 1, .top = 2 });
            if (rnd.boolean()) _ = e.border(1, blue);
            nodes[i] = if (e.kind == .div) e else nodes[0];
            _ = nodes[rnd.uintLessThan(usize, i)].child(e);
        }
        const cmds = try f.run(nodes[0], rnd.float(f32) * 300, rnd.float(f32) * 300);
        var depth: i32 = 0;
        for (cmds) |c| {
            switch (c) {
                .push_clip => depth += 1,
                .pop_clip => depth -= 1,
                else => {},
            }
            try testing.expect(depth >= 0);
        }
        try testing.expectEqual(@as(i32, 0), depth);
    }
}

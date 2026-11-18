//! Typed state owned by the app: `Entity(T)` handles into a `Store`, with dirty tracking.
//!
//! EXPERIMENTAL (see docs/ui-design.md). A handle is a small value (slot index plus generation), so it can be copied
//! into closures and elements freely; a handle to a released entity is detected, never dangling.
//!
//! Rules:
//! - `create` moves a value into the store and returns its handle. `get` returns a pointer valid until the next
//!   `create` or `release` (the store may move slots): do not keep it across them.
//! - `release` frees the entity (calling `value.deinit(gpa)` when `T` has such a method) and invalidates every handle to it.
//!   A slot is reused, with a new generation, so an old handle never reaches the new entity.
//! - `notify(e)` marks `e` dirty and, transitively, every entity subscribed to it (`subscribe(source, subscriber)`).
//!   Cycles terminate. A stale handle is a no-op everywhere. This is how a model change redraws the views showing it.
//! - `anyDirty`/`isDirty`/`clean`/`cleanAll` let the frame loop decide whether to draw and render each dirty view.
//! - `Store.deinit` releases everything that is left.
const std = @import("std");

/// An entity of any type; what `Entity(T).any()` gives and the dirty and subscription calls take.
pub const AnyEntity = struct {
    index: u32,
    generation: u32,
    type_hash: u64,
};

pub fn Entity(comptime T: type) type {
    return struct {
        const Self = @This();
        index: u32,
        generation: u32,

        pub fn any(e: Self) AnyEntity {
            return .{ .index = e.index, .generation = e.generation, .type_hash = typeHash(T) };
        }
    };
}

fn typeHash(comptime T: type) u64 {
    return std.hash.Wyhash.hash(0, @typeName(T));
}

pub const Store = struct {
    gpa: std.mem.Allocator,

    pub fn init(gpa: std.mem.Allocator) Store {
        return .{ .gpa = gpa };
    }

    pub fn deinit(s: *Store) void {
        _ = s;
        @panic("TODO");
    }

    pub fn create(s: *Store, comptime T: type, value: T) !Entity(T) {
        _ = s;
        _ = value;
        @panic("TODO");
    }

    /// Null for a released entity.
    pub fn get(s: *Store, comptime T: type, e: Entity(T)) ?*T {
        _ = s;
        _ = e;
        @panic("TODO");
    }

    /// Null for a released entity or when `e` is not a `T`.
    pub fn getAny(s: *Store, comptime T: type, e: AnyEntity) ?*T {
        _ = s;
        _ = e;
        @panic("TODO");
    }

    pub fn release(s: *Store, e: anytype) void {
        _ = s;
        _ = e;
        @panic("TODO");
    }

    pub fn isLive(s: *const Store, e: anytype) bool {
        _ = s;
        _ = e;
        @panic("TODO");
    }

    pub fn notify(s: *Store, e: anytype) void {
        _ = s;
        _ = e;
        @panic("TODO");
    }

    /// Notifying `source` also notifies `subscriber`. Subscribing twice is the same as once.
    pub fn subscribe(s: *Store, source: anytype, subscriber: anytype) !void {
        _ = s;
        _ = source;
        _ = subscriber;
        @panic("TODO");
    }

    pub fn unsubscribe(s: *Store, source: anytype, subscriber: anytype) void {
        _ = s;
        _ = source;
        _ = subscriber;
        @panic("TODO");
    }

    pub fn isDirty(s: *const Store, e: anytype) bool {
        _ = s;
        _ = e;
        @panic("TODO");
    }

    pub fn anyDirty(s: *const Store) bool {
        _ = s;
        @panic("TODO");
    }

    pub fn clean(s: *Store, e: anytype) void {
        _ = s;
        _ = e;
        @panic("TODO");
    }

    pub fn cleanAll(s: *Store) void {
        _ = s;
        @panic("TODO");
    }
};

// ---------------------------------------------------------------------------------------------------------------------
// Tests: the specification.

const testing = std.testing;

const Counter = struct { n: i32 };

const Owned = struct {
    buf: []u8,
    freed: *bool,
    fn deinit(o: *Owned, gpa: std.mem.Allocator) void {
        gpa.free(o.buf);
        o.freed.* = true;
    }
};

test "create, get and mutate" {
    var s = Store.init(testing.allocator);
    defer s.deinit();
    const e = try s.create(Counter, .{ .n = 1 });
    s.get(Counter, e).?.n += 41;
    try testing.expectEqual(@as(i32, 42), s.get(Counter, e).?.n);
}

test "a released entity is gone for every handle, and a reused slot is not reachable by the old handle" {
    var s = Store.init(testing.allocator);
    defer s.deinit();
    const a = try s.create(Counter, .{ .n = 1 });
    const a2 = a;
    s.release(a);
    try testing.expect(s.get(Counter, a) == null);
    try testing.expect(s.get(Counter, a2) == null);
    try testing.expect(!s.isLive(a));
    const b = try s.create(Counter, .{ .n = 2 });
    try testing.expect(s.get(Counter, a) == null);
    try testing.expectEqual(@as(i32, 2), s.get(Counter, b).?.n);
    try testing.expect(a.generation != b.generation or a.index != b.index);
}

test "getAny checks the type" {
    var s = Store.init(testing.allocator);
    defer s.deinit();
    const e = try s.create(Counter, .{ .n = 7 });
    try testing.expectEqual(@as(i32, 7), s.getAny(Counter, e.any()).?.n);
    try testing.expect(s.getAny(Owned, e.any()) == null);
}

test "release and deinit call T.deinit and free everything" {
    var freed_a = false;
    var freed_b = false;
    {
        var s = Store.init(testing.allocator);
        defer s.deinit();
        const a = try s.create(Owned, .{ .buf = try testing.allocator.alloc(u8, 16), .freed = &freed_a });
        _ = try s.create(Owned, .{ .buf = try testing.allocator.alloc(u8, 16), .freed = &freed_b });
        s.release(a);
        try testing.expect(freed_a and !freed_b);
    }
    try testing.expect(freed_b);
}

test "notify marks dirty, clean clears" {
    var s = Store.init(testing.allocator);
    defer s.deinit();
    const a = try s.create(Counter, .{ .n = 0 });
    const b = try s.create(Counter, .{ .n = 0 });
    try testing.expect(!s.anyDirty());
    s.notify(a);
    try testing.expect(s.isDirty(a) and !s.isDirty(b) and s.anyDirty());
    s.clean(a);
    try testing.expect(!s.anyDirty());
    s.notify(a);
    s.notify(b);
    s.cleanAll();
    try testing.expect(!s.anyDirty());
}

test "notify reaches subscribers, transitively, and unsubscribe stops it" {
    var s = Store.init(testing.allocator);
    defer s.deinit();
    const model = try s.create(Counter, .{ .n = 0 });
    const view = try s.create(Counter, .{ .n = 0 });
    const outer = try s.create(Counter, .{ .n = 0 });
    try s.subscribe(model, view);
    try s.subscribe(view, outer);
    try s.subscribe(model, view);
    s.notify(model);
    try testing.expect(s.isDirty(model) and s.isDirty(view) and s.isDirty(outer));
    s.cleanAll();
    s.unsubscribe(model, view);
    s.notify(model);
    try testing.expect(s.isDirty(model) and !s.isDirty(view) and !s.isDirty(outer));
}

test "subscription cycles terminate" {
    var s = Store.init(testing.allocator);
    defer s.deinit();
    const a = try s.create(Counter, .{ .n = 0 });
    const b = try s.create(Counter, .{ .n = 0 });
    try s.subscribe(a, b);
    try s.subscribe(b, a);
    s.notify(a);
    try testing.expect(s.isDirty(a) and s.isDirty(b));
}

test "stale handles are a no-op everywhere" {
    var s = Store.init(testing.allocator);
    defer s.deinit();
    const a = try s.create(Counter, .{ .n = 0 });
    const b = try s.create(Counter, .{ .n = 0 });
    try s.subscribe(a, b);
    s.release(b);
    s.notify(a);
    try testing.expect(s.isDirty(a) and !s.isDirty(b));
    s.release(b);
    s.notify(b);
    s.clean(b);
    try testing.expect(!s.anyDirty() or s.isDirty(a));
    try s.subscribe(b, a);
    s.unsubscribe(b, a);
}

test "releasing a subscribed entity leaves no dangling subscription" {
    var s = Store.init(testing.allocator);
    defer s.deinit();
    const model = try s.create(Counter, .{ .n = 0 });
    const view = try s.create(Counter, .{ .n = 0 });
    try s.subscribe(model, view);
    s.release(view);
    const view2 = try s.create(Counter, .{ .n = 0 });
    s.notify(model);
    try testing.expect(!s.isDirty(view2));
}

test "many create/release cycles reuse slots without leaking or aliasing" {
    var s = Store.init(testing.allocator);
    defer s.deinit();
    var old: [8]Entity(Counter) = undefined;
    for (&old, 0..) |*o, i| o.* = try s.create(Counter, .{ .n = @intCast(i) });
    for (old) |o| s.release(o);
    for (0..1000) |i| {
        const e = try s.create(Counter, .{ .n = @intCast(i) });
        for (old) |o| try testing.expect(s.get(Counter, o) == null);
        s.release(e);
    }
}

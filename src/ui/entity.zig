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
    slots: std.ArrayList(Slot) = .empty,
    /// Head of the intrusive free list threaded through released slots by `Slot.next_free`.
    free_head: u32 = no_slot,
    /// Bumped by every `notify`; `Slot.seen_epoch` compares against it to visit each slot at most once.
    epoch: u64 = 0,

    pub fn init(gpa: std.mem.Allocator) Store {
        return .{ .gpa = gpa };
    }

    pub fn deinit(s: *Store) void {
        for (s.slots.items) |*slot| {
            if (slot.ptr) |ptr| {
                if (slot.destroy) |destroy| destroy(ptr, s.gpa);
                slot.ptr = null;
            }
            slot.subscribers.deinit(s.gpa);
            slot.subscribers = .empty;
        }
        s.slots.deinit(s.gpa);
        s.slots = .empty;
        s.free_head = no_slot;
    }

    pub fn create(s: *Store, comptime T: type, value: T) !Entity(T) {
        var index = s.free_head;
        const reusing = index != no_slot;
        if (reusing) {
            s.free_head = s.slots.items[@as(usize, index)].next_free;
        } else {
            // The last u32 is the free-list sentinel, so no slot can use it as an index.
            if (s.slots.items.len >= max_slots) return error.OutOfMemory;
            index = @intCast(s.slots.items.len);
        }

        const ptr = try s.gpa.create(T);
        errdefer s.gpa.destroy(ptr);
        ptr.* = value;

        if (!reusing) try s.slots.append(s.gpa, .{});

        const slot = &s.slots.items[@as(usize, index)];
        slot.ptr = ptr;
        slot.type_hash = typeHash(T);
        slot.destroy = destroyFor(T);
        slot.dirty = false;
        slot.next_free = no_slot;
        if (slot.generation == 0) slot.generation = 1;
        return .{ .index = index, .generation = slot.generation };
    }

    /// Null for a released entity.
    pub fn get(s: *Store, comptime T: type, e: Entity(T)) ?*T {
        return s.getAny(T, e.any());
    }

    /// Null for a released entity or when `e` is not a `T`.
    pub fn getAny(s: *Store, comptime T: type, e: AnyEntity) ?*T {
        if (!s.liveAny(e)) return null;
        const slot = &s.slots.items[@as(usize, e.index)];
        if (slot.type_hash != typeHash(T)) return null;
        return @ptrCast(@alignCast(slot.ptr.?));
    }

    pub fn release(s: *Store, e: anytype) void {
        const a = asAny(e);
        if (!s.liveAny(a)) return;
        const slot = &s.slots.items[@as(usize, a.index)];

        if (slot.ptr) |ptr| {
            if (slot.destroy) |destroy| destroy(ptr, s.gpa);
        }
        slot.ptr = null;
        slot.destroy = null;
        slot.type_hash = 0;
        slot.dirty = false;
        slot.generation +%= 1;
        if (slot.generation == 0) slot.generation = 1;

        // Drop every subscription to the released entity, so no other slot keeps a stale handle.
        for (s.slots.items) |*other| removeSubscriber(other, a);
        slot.subscribers.deinit(s.gpa);
        slot.subscribers = .empty;

        // Intrusive free list: release allocates nothing and cannot fail.
        slot.next_free = s.free_head;
        s.free_head = a.index;
    }

    pub fn isLive(s: *const Store, e: anytype) bool {
        return s.liveAny(asAny(e));
    }

    pub fn notify(s: *Store, e: anytype) void {
        const a = asAny(e);
        if (!s.liveAny(a)) return;

        s.epoch +%= 1;
        if (s.epoch == 0) {
            // Wrapped: clear every mark so that no slot looks visited in the new epoch.
            for (s.slots.items) |*slot| slot.seen_epoch = 0;
            s.epoch = 1;
        }
        const epoch = s.epoch;

        // Depth-first walk over the subscription graph, with the worklist threaded through the slots
        // themselves (`Slot.stack_next`): notifying allocates nothing. `seen_epoch` visits each slot at
        // most once, so cycles terminate.
        var head = a.index;
        s.slots.items[@as(usize, head)].seen_epoch = epoch;
        s.slots.items[@as(usize, head)].stack_next = no_slot;

        while (head != no_slot) {
            const slot = &s.slots.items[@as(usize, head)];
            head = slot.stack_next;
            slot.dirty = true;
            for (slot.subscribers.items) |sub| {
                if (!s.liveAny(sub)) continue;
                const target = &s.slots.items[@as(usize, sub.index)];
                if (target.seen_epoch == epoch) continue;
                target.seen_epoch = epoch;
                target.stack_next = head;
                head = sub.index;
            }
        }
    }

    /// Notifying `source` also notifies `subscriber`. Subscribing twice is the same as once.
    pub fn subscribe(s: *Store, source: anytype, subscriber: anytype) !void {
        const src = asAny(source);
        const sub = asAny(subscriber);
        // A stale handle is a no-op, as everywhere else.
        if (!s.liveAny(src) or !s.liveAny(sub)) return;
        const slot = &s.slots.items[@as(usize, src.index)];
        for (slot.subscribers.items) |existing| {
            if (sameEntity(existing, sub)) return;
        }
        try slot.subscribers.append(s.gpa, sub);
    }

    pub fn unsubscribe(s: *Store, source: anytype, subscriber: anytype) void {
        const src = asAny(source);
        if (!s.liveAny(src)) return;
        removeSubscriber(&s.slots.items[@as(usize, src.index)], asAny(subscriber));
    }

    pub fn isDirty(s: *const Store, e: anytype) bool {
        const a = asAny(e);
        if (!s.liveAny(a)) return false;
        return s.slots.items[@as(usize, a.index)].dirty;
    }

    pub fn anyDirty(s: *const Store) bool {
        for (s.slots.items) |slot| {
            if (slot.dirty) return true;
        }
        return false;
    }

    pub fn clean(s: *Store, e: anytype) void {
        const a = asAny(e);
        if (!s.liveAny(a)) return;
        s.slots.items[@as(usize, a.index)].dirty = false;
    }

    pub fn cleanAll(s: *Store) void {
        for (s.slots.items) |*slot| slot.dirty = false;
    }

    fn liveAny(s: *const Store, e: AnyEntity) bool {
        if (e.index >= s.slots.items.len) return false;
        const slot = &s.slots.items[@as(usize, e.index)];
        return slot.ptr != null and slot.generation == e.generation and slot.type_hash == e.type_hash;
    }
};

/// The free-list sentinel, and the reason a store holds fewer than `no_slot` slots: a handle's index is a `u32`.
const no_slot: u32 = std.math.maxInt(u32);

/// Slots are indexed by `u32`, the largest index being `no_slot - 1`.
const max_slots: usize = std.math.maxInt(u32);

/// One slot: the type-erased value and the state that outlives the values that use it.
const Slot = struct {
    /// Bumped on reuse; a handle is live only when it carries the slot's current generation.
    generation: u32 = 0,
    type_hash: u64 = 0,
    /// The allocated value, or null when the slot is free.
    ptr: ?*anyopaque = null,
    /// Calls `T.deinit(gpa)` when `T` has one, then frees the value itself.
    destroy: ?*const fn (ptr: *anyopaque, gpa: std.mem.Allocator) void = null,
    dirty: bool = false,
    /// Entities notified when this one is notified.
    subscribers: std.ArrayList(AnyEntity) = .empty,
    /// Next free slot; only meaningful while `ptr` is null.
    next_free: u32 = no_slot,
    /// The `Store.epoch` of the `notify` that last visited this slot.
    seen_epoch: u64 = 0,
    /// Intrusive worklist link used by `notify`; not meaningful outside it.
    stack_next: u32 = no_slot,
};

/// Accept both `Entity(T)` and `AnyEntity` in the calls that take `anytype`.
fn asAny(e: anytype) AnyEntity {
    const E = @TypeOf(e);
    if (comptime @hasDecl(E, "any")) return e.any();
    return e;
}

fn sameEntity(a: AnyEntity, b: AnyEntity) bool {
    return a.index == b.index and a.generation == b.generation and a.type_hash == b.type_hash;
}

fn removeSubscriber(slot: *Slot, e: AnyEntity) void {
    var i: usize = 0;
    while (i < slot.subscribers.items.len) {
        if (sameEntity(slot.subscribers.items[i], e)) {
            _ = slot.subscribers.swapRemove(i);
        } else {
            i += 1;
        }
    }
}

/// Whether `T` has the `deinit(gpa)` method the store calls on release. `@hasDecl` needs a container type.
fn hasDeinit(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .@"struct", .@"union", .@"enum", .@"opaque" => @hasDecl(T, "deinit"),
        else => false,
    };
}

/// A type-erased destructor for values of type `T`, allocated by `create`.
fn destroyFor(comptime T: type) *const fn (ptr: *anyopaque, gpa: std.mem.Allocator) void {
    return struct {
        fn destroy(ptr: *anyopaque, gpa: std.mem.Allocator) void {
            const value: *T = @ptrCast(@alignCast(ptr));
            if (comptime hasDeinit(T)) value.deinit(gpa);
            gpa.destroy(value);
        }
    }.destroy;
}

// ---------------------------------------------------------------------------------------------------------------------
// Tests: the specification.

const testing = std.testing;

const Counter = struct { n: i32 };

const Owned = struct {
    buf: []u8,
    freed: *bool,
    pub fn deinit(o: *Owned, gpa: std.mem.Allocator) void {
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

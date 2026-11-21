//! Fails when a `gris` tier imports a tier above it, or one it may not see.
//!
//! The tiers are directories under `src/`, lowest to highest:
//!
//!   0  geom, input            rectangles and points; keys and pointer events
//!   1  model, platform        state with no drawing; the window system. Neither sees the other.
//!   2  render/{gpu,gl,metal}  the GPU behind one comptime switch
//!   3  render/font
//!   4  render/paint, app/config
//!   5  app, grid              the loop; the cell grid (it draws with a `Canvas`)
//!   6  gris.zig               the module root, which may import everything
//!
//! A file may import its own tier or a lower one, except that `model` and `platform` are side by side and
//! `geom` and `input` see only `geom`. Nothing may reach outside `src/`: no app, no protocol.
//!
//! Run by `zig build check-layers` (and by `zig build check`).
const std = @import("std");

const Tier = struct {
    /// A path prefix under `src/` (a directory with a trailing slash, or a file).
    prefix: []const u8,
    rank: u8,
};

/// Longest matching prefix wins.
const tiers = [_]Tier{
    .{ .prefix = "geom", .rank = 0 },
    .{ .prefix = "input/", .rank = 0 },
    .{ .prefix = "model/", .rank = 1 },
    .{ .prefix = "platform/", .rank = 1 },
    .{ .prefix = "render/gpu.zig", .rank = 2 },
    .{ .prefix = "render/gl/", .rank = 2 },
    .{ .prefix = "render/metal/", .rank = 2 },
    .{ .prefix = "render/font/", .rank = 3 },
    .{ .prefix = "render/paint/", .rank = 4 },
    .{ .prefix = "app/config.zig", .rank = 4 },
    .{ .prefix = "app/", .rank = 5 },
    .{ .prefix = "grid", .rank = 5 },
    .{ .prefix = "gris.zig", .rank = 6 },
};

fn tierOf(path: []const u8) ?Tier {
    var best: ?Tier = null;
    for (tiers) |t| {
        if (!std.mem.startsWith(u8, path, t.prefix)) continue;
        if (best == null or t.prefix.len > best.?.prefix.len) best = t;
    }
    return best;
}

fn startsWithDir(path: []const u8, dir: []const u8) bool {
    return std.mem.startsWith(u8, path, dir);
}

/// What `source` (a path under `src/`) may import, beyond "its own tier or lower".
fn allowed(source: []const u8, target: []const u8) bool {
    const s = tierOf(source) orelse return true;
    const t = tierOf(target) orelse return true;
    if (s.rank == 6) return true; // the module root
    // Known wart, kept on purpose by the move: `grid` reads `Rect`, `Color`, `Canvas`, `Font` and the test `Driver`
    // through the module root (`const gfx = @import("gris.zig")`), which in turn re-exports `grid`. Narrowing those
    // imports to the files that own the types is the API pass, not the move.
    if (startsWithDir(source, "grid") and std.mem.eql(u8, target, "gris.zig")) return true;
    if (t.rank > s.rank) return false;
    if (s.rank == 0) {
        // geom sees only geom; input sees geom and input
        if (startsWithDir(source, "geom")) return startsWithDir(target, "geom");
        return startsWithDir(target, "geom") or startsWithDir(target, "input/");
    }
    if (s.rank == 1) {
        // model and platform are side by side: each sees the tier below and itself, not the other
        if (startsWithDir(source, "model/")) return t.rank == 0 or startsWithDir(target, "model/");
        return t.rank == 0 or startsWithDir(target, "platform/");
    }
    if (t.rank == 1) {
        // above the side-by-side tier: render and app see `platform`; render may see `model` only where it draws a model
        // (`render/` never does today, `grid` and `app` see both)
        if (startsWithDir(source, "render/")) return startsWithDir(target, "platform/");
        return true;
    }
    return true;
}

/// Walks `src/` and exits non-zero on a violation.
pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;

    var dir = try std.Io.Dir.cwd().openDir(io, "src", .{ .iterate = true });
    defer dir.close(io);
    var walker = try dir.walk(gpa);
    defer walker.deinit();

    var violations: usize = 0;
    var files: usize = 0;
    while (try walker.next(io)) |entry| {
        if (entry.kind != .file or !std.mem.endsWith(u8, entry.path, ".zig")) continue;
        if (tierOf(entry.path) == null) {
            std.debug.print("no tier: {s}\n", .{entry.path});
            violations += 1;
            continue;
        }
        files += 1;

        const source = try entry.dir.readFileAlloc(io, entry.basename, gpa, .limited(1 << 20));
        defer gpa.free(source);

        var rest = source;
        while (std.mem.indexOf(u8, rest, "@import(\"")) |at| {
            const after = rest[at + "@import(\"".len ..];
            const end = std.mem.indexOfScalar(u8, after, '"') orelse break;
            const import_path = after[0..end];
            rest = after[end..];
            if (!std.mem.endsWith(u8, import_path, ".zig")) {
                // std, builtin and the generated C modules are fine; any other name would be another package
                const ok = std.mem.eql(u8, import_path, "std") or std.mem.eql(u8, import_path, "builtin") or
                    std.mem.eql(u8, import_path, "x11_c") or std.mem.eql(u8, import_path, "wayland_c");
                if (!ok) {
                    std.debug.print("unknown module: {s} imports \"{s}\"\n", .{ entry.path, import_path });
                    violations += 1;
                }
                continue;
            }

            const base = std.fs.path.dirname(entry.path) orelse "";
            const resolved = try std.fs.path.resolveAlloc(gpa, &.{ base, import_path });
            defer gpa.free(resolved);
            if (std.fs.path.isAbsolute(resolved) or std.mem.startsWith(u8, resolved, "..")) {
                std.debug.print("outside src: {s} imports {s}\n", .{ entry.path, import_path });
                violations += 1;
                continue;
            }
            if (!allowed(entry.path, resolved)) {
                std.debug.print("layer violation: {s} imports {s}\n", .{ entry.path, resolved });
                violations += 1;
            }
        }
    }

    if (violations != 0) {
        std.debug.print("{d} layer violation(s)\n", .{violations});
        std.process.exit(1);
    }
    std.debug.print("layers: ok ({d} files)\n", .{files});
}

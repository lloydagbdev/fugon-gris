const std = @import("std");
const system = @import("build/system.zig");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const gris = b.addModule("gris", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });
    system.configure(b, gris, target, optimize);

    const run_tests = b.addRunArtifact(b.addTest(.{ .root_module = gris }));
    b.step("test", "Run the tests").dependOn(&run_tests.step);
}

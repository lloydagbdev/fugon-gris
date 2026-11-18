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

    // EXPERIMENTAL: `ui`, a prototyping framework on top of gris (docs/ui-design.md). It imports gris, never the reverse,
    // and nothing in the `gris` module above depends on it.
    const ui = b.addModule("ui", .{
        .root_source_file = b.path("src/ui/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "gris", .module = gris }},
    });
    const run_ui_tests = b.addRunArtifact(b.addTest(.{ .root_module = ui }));
    b.step("test-ui", "Run the ui tests (experimental)").dependOn(&run_ui_tests.step);

    const demo = b.addExecutable(.{
        .name = "ui-demo",
        .root_module = b.createModule(.{
            .root_source_file = b.path("examples/ui_demo.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "ui", .module = ui }},
        }),
    });
    b.step("ui-demo", "Build the ui demo (experimental)").dependOn(&b.addInstallArtifact(demo, .{}).step);
    b.step("run-ui-demo", "Run the ui demo (experimental)").dependOn(&b.addRunArtifact(demo).step);
}

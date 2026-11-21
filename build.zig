//! `gris`: a small toolkit for GPU-drawn desktop apps, built as one package with one module (`gris`, rooted at
//! `src/gris.zig`). The tiers inside it (`geom`, `input`, `model`, `platform`, `render`, `app`, `grid`) are
//! directories, not packages; `build/check_layers.zig` keeps their import direction.
//!
//! A complete project on its own: `zig build check` here formats, builds the examples, runs the tests and
//! checks the layers. Whoever depends on this package must pass `-Dwayland-protocols` on to it the same way
//! every time (see `build/system.zig`), or the build holds two copies of `gris`.
const std = @import("std");
const system = @import("build/system.zig");
const gris_examples = @import("build/examples.zig");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const gris = system.addModule(b, target, optimize);

    const test_step = b.step("test", "Run the gris tests and the example tests");
    const unit = b.addRunArtifact(b.addTest(.{ .root_module = gris }));
    b.step("test-gris", "Run only the gris tests (src)").dependOn(&unit.step);
    test_step.dependOn(&unit.step);

    const ex = gris_examples.add(b, gris, target, optimize);
    if (ex.tests) |t| test_step.dependOn(t);

    const layers = b.addRunArtifact(b.addExecutable(.{
        .name = "check-layers",
        .root_module = b.createModule(.{
            .root_source_file = b.path("build/check_layers.zig"),
            .target = b.graph.host,
            .optimize = .Debug,
        }),
    }));
    layers.setCwd(b.path("."));
    b.step("check-layers", "Fail when a lower gris tier imports a higher one").dependOn(&layers.step);

    const fmt = b.addSystemCommand(&.{ b.graph.zig_exe, "fmt", "--check", "build.zig", "build.zig.zon", "build", "src", "examples" });
    fmt.setCwd(b.path("."));
    const check = b.step("check", "Format, build examples, run tests, check layers");
    check.dependOn(&fmt.step);
    check.dependOn(ex.step);
    check.dependOn(test_step);
    check.dependOn(&layers.step);
}

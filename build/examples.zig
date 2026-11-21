//! The gris examples: the canonical call sites. `add` builds and installs them, creates a `run-*` step for
//! each, and returns the aggregate `examples` step plus the headless test.
const std = @import("std");

/// The step that builds the examples and their headless test.
pub const Examples = struct {
    step: *std.Build.Step,
    tests: ?*std.Build.Step = null,
};

const Example = struct {
    name: []const u8,
    root: []const u8,
    run: []const u8,
    desc: []const u8,
    default: bool = false,
};

const list = [_]Example{
    .{
        .name = "example-minimal",
        .root = "examples/app/minimal.zig",
        .run = "run-minimal",
        .desc = "Run the minimal example",
    },
    .{
        .name = "example-click",
        .root = "examples/app/click.zig",
        .run = "run-click",
        .desc = "Run the click example",
        .default = true,
    },
    .{
        .name = "example-custom-frame",
        .root = "examples/app/custom_frame.zig",
        .run = "run-custom-frame",
        .desc = "Run the custom decoration example",
    },
    .{
        .name = "example-gallery",
        .root = "examples/app/gallery.zig",
        .run = "run-gallery",
        .desc = "Run the gallery example",
    },
};

/// Examples with a test of their own: the headless driver test.
const test_roots = [_][]const u8{
    "examples/app/test.zig",
};

/// Builds and installs the gris examples; returns their step and headless test.
pub fn add(
    b: *std.Build,
    gris: *std.Build.Module,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
) Examples {
    const step = b.step("examples", "Build the gris examples");
    for (list) |e| {
        const exe = addApp(b, e.name, e.root, gris, target, optimize);
        step.dependOn(&exe.step);
        b.installArtifact(exe);
        addRun(b, e.run, e.desc, exe);
        if (e.default) addRun(b, "run", e.desc, exe);
    }

    const tests = b.step("example-tests", "Run the examples' own tests");
    for (test_roots) |root| tests.dependOn(&addTest(b, root, gris, target, optimize).step);
    return .{
        .step = step,
        .tests = tests,
    };
}

/// An app executable with `@import("gris")` wired in.
fn addApp(
    b: *std.Build,
    name: []const u8,
    root: []const u8,
    gris: *std.Build.Module,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
) *std.Build.Step.Compile {
    return b.addExecutable(.{
        .name = name,
        .root_module = appModule(b, root, gris, target, optimize),
    });
}

/// A `run-*` step for one app.
fn addRun(b: *std.Build, name: []const u8, desc: []const u8, exe: *std.Build.Step.Compile) void {
    const step = b.step(name, desc);
    const run_cmd = b.addRunArtifact(exe);
    run_cmd.addPassthruArgs();
    step.dependOn(&run_cmd.step);
}

/// A test executable for one example, with `@import("gris")` wired in.
fn addTest(
    b: *std.Build,
    root: []const u8,
    gris: *std.Build.Module,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
) *std.Build.Step.Run {
    return b.addRunArtifact(b.addTest(.{ .root_module = appModule(b, root, gris, target, optimize) }));
}

/// A module for an app or test that imports `gris` by name.
fn appModule(
    b: *std.Build,
    root: []const u8,
    gris: *std.Build.Module,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
) *std.Build.Module {
    return b.createModule(.{
        .root_source_file = b.path(root),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "gris", .module = gris }},
    });
}

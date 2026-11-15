const std = @import("std");

pub fn configure(
    b: *std.Build,
    mod: *std.Build.Module,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
) void {
    mod.link_libc = true;
    mod.addIncludePath(b.path("src/render/font"));

    switch (target.result.os.tag) {
        .windows => {
            const libs = [_][]const u8{ "opengl32", "gdi32", "user32", "ole32", "imm32", "dwrite" };
            for (libs) |lib| mod.linkSystemLibrary(lib, .{});
            mod.link_libcpp = true;
            mod.addCSourceFile(.{
                .file = b.path("src/render/font/dwrite_shim.cpp"),
                .flags = &.{ "-std=c++17", "-w" },
            });
            return;
        },
        .linux => {},
        else => @panic("gris: unsupported target"),
    }

    const libs = [_][]const u8{
        "GL",
        "freetype",
        "fontconfig",
        "EGL",
        "X11",
        "wayland-client",
        "wayland-egl",
        "wayland-cursor",
        "xkbcommon",
    };
    for (libs) |lib| mod.linkSystemLibrary(lib, .{});
    const c_sources = [_][]const u8{
        "src/render/font/ft_shim.c",
        "src/render/font/fc_shim.c",
        "src/platform/x11_ime.c",
    };
    for (c_sources) |file| mod.addCSourceFile(.{ .file = b.path(file), .flags = &.{"-w"} });

    const protocols_dir = b.option(
        []const u8,
        "wayland-protocols",
        "directory holding the wayland-protocols XML (default /usr/share/wayland-protocols)",
    ) orelse "/usr/share/wayland-protocols";
    const protocols = [_]struct { xml: []const u8, name: []const u8 }{
        .{ .xml = "stable/xdg-shell/xdg-shell.xml", .name = "xdg-shell" },
        .{ .xml = "unstable/xdg-decoration/xdg-decoration-unstable-v1.xml", .name = "xdg-decoration-unstable-v1" },
        .{ .xml = "staging/fractional-scale/fractional-scale-v1.xml", .name = "fractional-scale-v1" },
        .{ .xml = "stable/viewporter/viewporter.xml", .name = "viewporter" },
        .{ .xml = "unstable/text-input/text-input-unstable-v3.xml", .name = "text-input-unstable-v3" },
        .{ .xml = "unstable/primary-selection/primary-selection-unstable-v1.xml", .name = "primary-selection-unstable-v1" },
    };
    const generated = b.addWriteFiles();
    for (protocols) |p| {
        const xml: std.Build.LazyPath = .{ .cwd_relative = b.fmt("{s}/{s}", .{ protocols_dir, p.xml }) };
        const header = b.addSystemCommand(&.{ "wayland-scanner", "client-header" });
        header.addFileArg(xml);
        const header_out = header.addOutputFileArg(b.fmt("{s}-client-protocol.h", .{p.name}));
        const code = b.addSystemCommand(&.{ "wayland-scanner", "private-code" });
        code.addFileArg(xml);
        const code_out = code.addOutputFileArg(b.fmt("{s}-protocol.c", .{p.name}));
        _ = generated.addCopyFile(header_out, b.fmt("{s}-client-protocol.h", .{p.name}));
        mod.addCSourceFile(.{
            .file = generated.addCopyFile(code_out, b.fmt("{s}-protocol.c", .{p.name})),
            .flags = &.{"-w"},
        });
    }
    mod.addIncludePath(generated.getDirectory());

    const x11_c = b.addTranslateC(.{
        .root_source_file = b.path("src/platform/x11_c.h"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    mod.addImport("x11_c", x11_c.createModule());
    const wayland_c = b.addTranslateC(.{
        .root_source_file = b.path("src/platform/wayland_c.h"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    wayland_c.addIncludePath(generated.getDirectory());
    mod.addImport("wayland_c", wayland_c.createModule());
}

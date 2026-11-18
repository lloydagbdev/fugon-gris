# gris

The windowing, GPU and drawing layer under the Fugon editor: native windows and input (X11, Wayland, Win32), an OpenGL
renderer, font lookup and glyph rasterization, and a canvas to draw on. Internal to Fugon for now; not a framework.

> **`ui` is experimental.** `src/ui` (module `ui`, [docs/ui-design.md](docs/ui-design.md)) is a prototyping framework built on gris. The flat
> `gris` interface is what Fugon uses and is frozen for it: changes are additive only, and `gris` never depends on `ui`.

```zig
var window = try gris.Window.init(gpa, .{ .title = "app" });
defer window.deinit();
var gpu = try gris.Gpu.init(gpa, &window);
defer gpu.deinit();

while (window.nextFrame()) |frame| {
    var canvas = gpu.begin(&window) orelse continue;
    defer canvas.end();
    canvas.rect(frame.bounds, .{ .fill = gris.Color.rgb(28, 30, 38) });
}
```

`window.nextFrame()` sleeps until there is a reason for a frame (input, an expose, a resize, a requested frame or timer,
a wake) and returns the first frame before any sleeping.

Use it as a Zig dependency:

```sh
zig fetch --save git+https://code.nukli.dev/fugon-dev/fugon-gris.git
```

```zig
const gris = b.dependency("gris", .{ .target = target, .optimize = optimize }).module("gris");
```

Linux needs the development packages for GL, EGL, freetype, fontconfig, X11, wayland-client, wayland-egl,
wayland-cursor and xkbcommon, plus `wayland-scanner` and the wayland-protocols XML (`-Dwayland-protocols=/path` when it
is not in `/usr/share/wayland-protocols`). Windows needs only system libraries. There is no macOS backend yet.

```sh
zig build test
```

What is still to rework, and what belongs here and what does not: [docs/gris-rework.md](docs/gris-rework.md).

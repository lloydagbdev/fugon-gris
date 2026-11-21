//! The macOS window: PLACEHOLDER, not written. It will be a `Window` with the surface of
//! `x11.zig` and `win32.zig` (create from a `Config`, events, size and position, cursor,
//! title, clipboard, IME preedit, `wake`, extra file descriptors in the wait), selected in
//! `window.zig` with a `cocoa` arm of `Os` and of `Platform`. It will hand the GPU layer
//! `Native.cocoa`, the NSView whose layer is a CAMetalLayer.
//!
//! What macOS needs that the other backends get from their libraries: an NSApplication and
//! run loop (the wait is a CFRunLoop run, not `poll`), a way to wake it from another thread
//! (a CFRunLoopSource instead of the self-pipe in `wake.zig`), child-process descriptors
//! watched with kqueue or a CFFileDescriptor (instead of `watchfds.zig`), and NSPasteboard
//! for the clipboard (instead of `clipboard.zig`).
//! Written in Zig over a small Objective-C shim, like the font shims. Needs a Mac to build
//! and test.

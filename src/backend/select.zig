const builtin = @import("builtin");

// Comptime backend selection, not a vtable: a backend the target does not use
// is never analysed, so it cannot link. A target without a backend is a compile
// error rather than a stub that answers "unavailable", and so is a call to a
// `Platform` or `Window` method its backend does not have: the wrapper in
// `window.zig` is analysed only where it is called.
pub const active = switch (builtin.target.os.tag) {
    .linux => @import("linux/Wayland.zig"),
    .windows => @import("windows/Win32.zig"),
    else => @compileError("lenore-platform has no backend for " ++ @tagName(builtin.target.os.tag)),
};

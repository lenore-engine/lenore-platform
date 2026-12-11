# lenore-platform

A windowing library is usually an abstraction over several systems, and it sees each of them through the narrowest common window. On Wayland that hides most of what the compositor offers: layer surfaces for bars and overlays, session locks, popups placed by the compositor, fractional scale, relative pointer motion. `lenore-platform` is a native Wayland client first. It speaks those protocols directly and exposes them as they are. Window, input, the clock, audio output and the system font are the parts of an engine that touch the operating system, and this module holds all of them.

It is part of [Lenore](https://github.com/lenore-engine/lenore), and it has no graphics API and no sibling dependency. It exposes native handles. The Vulkan surface is created from them by `lenore-gpu`.

---

## A window and its events

```zig
const platform = @import("lenore-platform");

const clock: platform.Clock = .init(io);
var host: platform.Platform = try .init();
defer host.deinit();
var window = try host.createWindow(.{
    .preferred = .{ .width = 1280, .height = 720 },
    .title = "Lenore",
    .app_id = "lenore",
});
defer window.deinit();

var input: platform.Input = try .init(gpa, clock, platform.initial_event_capacity, platform.max_event_capacity);
defer input.deinit();
window.captureInput(&input);

while (!window.shouldClose()) {
    host.waitEvents();
    const batch = input.takeBatch() catch continue; // error.InputEventOverflow: the batch was discarded
    defer input.releaseBatch();
    for (batch) |event| handle(event);
}
```

`Platform` and `Window` are returned by value, and nothing the compositor holds points into a `Platform`. A `Window` begins producing events at `captureInput`, which receives it at the address the caller keeps. libwayland holds that address from then on, so **a window must not be moved after `captureInput`**. That is the one lifetime rule the API cannot enforce.

Events from one pump arrive as a batch, and a batch that overflows the queue's maximum is discarded whole and counted, never delivered half. Adjacent pointer motion is coalesced: absolute positions replace one another, relative deltas accumulate. Idle means asleep. `waitEvents`, `waitEventsTimeout` and `waitEventsWith` block on the connection and any extra descriptors, and none of them polls.

---

## More than a toplevel

| Surface | Protocol | For |
| --- | --- | --- |
| `createWindow` | `xdg-shell`, `xdg-decoration` | an application window |
| `createLayerSurface` | `wlr-layer-shell` v5 | bars, docks, overlays and wallpapers anchored to an output's edges |
| `createPopup` | `xdg-shell` popups | menus and tooltips the compositor keeps on screen |
| `lockSession`, `createLockSurface` | `ext-session-lock-v1` | a lock screen, one surface per output |

Beside them, the module uses `fractional-scale-v1` with `viewporter` for exact scaling, `cursor-shape-v1`, `pointer-constraints` and `relative-pointer` for mouse look, `pointer-gestures`, `ext-data-control-v1` for the clipboard and `ext-workspace-v1`. Keyboard input goes through xkbcommon with the compositor's keymap, and keys are reported both as physical positions and as text.

The protocol XML is vendored in `protocols/`, pinned to wayland 1.26.0 and wayland-protocols 1.49, and the Zig bindings generated from it by `tools/scanner.zig` are committed. `tools/verify-tables.py` diffs them against what the canonical `wayland-scanner` produces from the same XML, because a wrong message signature corrupts libwayland at the first request instead of failing to compile. The module builds from its own directory with no system `wayland-protocols`.

---

## Bound by hand, loaded when needed

libwayland-client is linked, and cannot be avoided: the `wl_display` handed to `vkCreateWaylandSurfaceKHR` has to be one the driver can drive. Its C headers are not translated. Every request wrapper in them is `static inline` with no symbol behind it, so the handful of real entry points are declared by hand against wayland 1.26.0.

Two libraries are not linked at all:

- **fontconfig** is opened at run time. `findSystemFont` asks for a generic family such as `sans-serif`, and the answer is whatever the user configured. A font path baked into a program is that question answered wrongly at build time. Without fontconfig the lookup reports that nothing is available, and the program still runs.
- **PipeWire** (`libpipewire-0.3.so.0`) is opened when audio output is. Its render callback runs on PipeWire's realtime thread: it fills every sample and never allocates, locks or blocks.

---

## Other targets

Backends are chosen at compile time, not through a vtable. A backend the target does not use is never analysed, so it cannot fail to link. A target with no backend, or a call its backend does not provide, is a compile error, never a stub that answers "unavailable".

Linux on Wayland is the supported target. A Win32 backend is in progress: it covers the window, input and the system font through DirectWrite so far. Audio output is Linux-only for now.

---

## Building

Zig 0.17.1. Building on Linux needs the development files of `wayland-client` and `xkbcommon`.

```sh
zig build test
```

`tools/verify-keycodes.py` re-checks the transcribed evdev codes against the kernel header. After revendoring a protocol, `zig build protocols` regenerates the bindings.

As a dependency:

```sh
zig fetch --save git+https://github.com/lenore-engine/lenore-platform
```

```zig
const platform = b.dependency("lenore_platform", .{ .target = target, .optimize = optimize });
module.addImport("lenore-platform", platform.module("lenore-platform"));
```

## Licence

BSD-3-Clause; see [`LICENSE`](LICENSE). The protocol files in `protocols/` keep their upstream copyright headers; see `protocols/SOURCES`.

const platform = @import("lenore-platform");

// What the compiler would otherwise never look at.
//
// A test reaches only what it calls, and this module's surface begins at a
// window, which a test cannot open: a suite that tried would need a compositor.
// Referencing a function compiles its body, so this is what keeps
// `zig build test` a check on the window layer rather than only on the ring and
// the clock beside it.
//
// Anything here that gains a test which really calls it should lose its line.

test "the window-facing surface is compiled" {
    _ = &platform.Platform.init;
    _ = &platform.Platform.deinit;
    _ = &platform.Platform.nativeDisplay;
    _ = &platform.Platform.createWindow;
    if (comptime @import("builtin").target.os.tag == .linux) {
        _ = &platform.Platform.createLayerSurface;
        _ = &platform.Platform.createPopup;
        _ = &platform.Platform.outputs;
        _ = &platform.Platform.lockSession;
        _ = &platform.Platform.sessionLock;
        _ = &platform.Platform.unlockSession;
        _ = &platform.Platform.createLockSurface;
        _ = &platform.Window.setKeyboardFocus;
        _ = &platform.Window.setLayerSize;
        _ = &platform.Window.setLayerMargin;
        _ = &platform.Window.resizePopup;
        _ = &platform.Window.popupPlace;
        _ = &platform.Window.setInputRegion;
        _ = &platform.Window.setAspect;
        _ = &platform.Window.setMinSize;
        _ = &platform.Window.bounds;
        _ = &platform.Window.setSize;
        _ = &platform.Window.showPixels;
        _ = &platform.Window.requestFrame;
        _ = &platform.Window.framePending;
        _ = &platform.Platform.waitEventsWith;
    }
    _ = &platform.Platform.pollEvents;
    _ = &platform.Platform.waitEvents;
    _ = &platform.Platform.waitEventsTimeout;

    _ = &platform.Window.deinit;
    _ = &platform.Window.shouldClose;
    _ = &platform.Window.nativeHandles;
    _ = &platform.Window.captureInput;
    _ = &platform.Window.releaseInput;
    _ = &platform.Window.setCursorMode;
    _ = &platform.Window.setFullscreen;
    _ = &platform.Window.clipboardText;
    _ = &platform.Window.setClipboardText;
}

test "the audio server-facing surface is compiled" {
    const os = @import("builtin").target.os.tag;
    if (comptime os == .linux or os == .windows) {
        _ = &platform.AudioOutput.open;
        _ = &platform.AudioOutput.close;
        _ = &platform.AudioOutput.setActive;
        _ = &platform.AudioOutput.state;
        _ = &platform.AudioOutput.processFailure;
    }
}

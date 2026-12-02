const std = @import("std");
const backend = @import("backend/select.zig").active;
const Extent2D = @import("types.zig").Extent2D;
const Input = @import("input.zig").Input;

// Native surface handles, for whoever creates a graphics surface from them.
// Opaque pointers rather than the OS types: the consumer knows which arm it
// asked for and casts.
//
// Every arm is declared on every target. Which one can occur is the backend's
// property and `backend/select.zig` already settles it, so narrowing the union
// as well would put that decision in two places.
pub const NativeHandles = union(enum) {
    wayland: struct { display: *anyopaque, surface: *anyopaque },
    // The module the window class was registered from and the window itself,
    // which are the two handles VkWin32SurfaceCreateInfoKHR names.
    win32: struct { hinstance: *anyopaque, hwnd: *anyopaque },
};

// The display connection alone, which exists before the first window does.
//
// A graphics backend has to pick a device that can present, and the query that
// answers that without a surface takes a queue family and the connection:
// `vkGetPhysicalDeviceWaylandPresentationSupportKHR` takes a `wl_display`
// (vk.xml, registry 1.4.350). So each arm carries what its command takes and
// nothing more.
//
// The Wayland pointer repeats what `NativeHandles` already carries per window,
// and that repetition is the point. One union whose arm pairs a display with
// its surface cannot be handed a surface belonging to another connection; two
// values arriving separately can, and nothing in the types would say so.
pub const NativeDisplay = union(enum) {
    wayland: struct { display: *anyopaque },
    // Empty because the command takes nothing else:
    // `vkGetPhysicalDeviceWin32PresentationSupportKHR` is a physical device and
    // a queue family (vk.xml, registry 1.4.350). A Win32 process has one
    // desktop session and no connection object to name.
    win32: struct {},
};

// What a window is opened with.
//
// A struct rather than three parameters because two of them are strings, and
// a title and an app id passed in the wrong order compile.
pub const WindowOptions = struct {
    // A request, not a size. The compositor decides, and the decision arrives
    // as the first SurfaceMetrics event.
    preferred: Extent2D,
    // What a person reads in a title bar or a task list.
    title: [:0]const u8,
    // Which application this window belongs to. A compositor may group windows
    // by it and use it to decide how to launch the application, and the
    // suggested value is the basename of the application's desktop file, such
    // as "org.freedesktop.FooViewer" (xdg-shell.xml, xdg_toplevel.set_app_id).
    app_id: [:0]const u8,
    // The proportions the window keeps while it floats. See `Aspect`.
    aspect: ?Aspect = null,
    // The size below which the compositor is asked not to configure the
    // window, in logical units. A request: the compositor may ignore it
    // (xdg-shell.xml, xdg_toplevel.set_min_size). It is not fitted to `aspect`,
    // so one that does not match leaves a floating window free to be smaller
    // than it on the side the proportions shrink.
    min_size: ?Extent2D = null,
};

// A width-to-height ratio a window keeps, such as a picture's.
//
// The protocol has no request for one, so it is kept by answering: a size
// the compositor proposes is shrunk on one axis to the largest of these
// proportions inside it. That is allowed while a window is resized, where the
// proposed size is a maximum that a client with an aspect ratio may stay under
// (xdg-shell.xml, xdg_toplevel.state, resizing), and while it floats, where a
// proposed size is a hint (xdg_toplevel.configure). A maximized window must
// take the size it is given (the same enum, maximized) and a fullscreen one
// covers its output only at that size (fullscreen), so in those two the ratio
// is set aside until the window is neither. The tiled states do not set it
// aside: they say which edges to draw without shadow (tiled_left and the
// others), not what size to take, and a compositor may report them for a
// window that floats. niri does, for every window, under `prefer-no-csd`
// (niri wiki, Configuration: Miscellaneous).
pub const Aspect = struct {
    width: u31,
    height: u31,
};

// The largest size of `aspect`'s proportions inside `size`, each side at least
// one. An aspect with a zero side keeps nothing and returns `size`.
pub fn fitAspect(size: Extent2D, aspect: Aspect) Extent2D {
    if (aspect.width == 0 or aspect.height == 0) return size;
    const width: u64 = size.width;
    const height: u64 = size.height;
    // Whichever axis runs out first decides, and the other is rounded down so
    // the result stays inside `size`. Both products fit: a u32 by a u31.
    if (width * aspect.height <= height * aspect.width) return .{
        .width = size.width,
        .height = @intCast(@max(1, width * aspect.height / aspect.width)),
    };
    return .{
        .width = @intCast(@max(1, height * aspect.width / aspect.height)),
        .height = size.height,
    };
}

// What a floating window takes when it is `current` and the compositor
// proposes `proposed` for a reason other than a drag: a key binding or a
// request from a script, which change one side and leave the other as it was.
// `fitAspect` would shrink that side straight back, since the other side holds
// the proportions inside it, and the request would do nothing. Here the side
// the compositor moved decides and the other follows it, past the proposed
// size if it must. That is allowed where a proposed size is a hint
// (xdg_toplevel.configure) and not where it is a maximum (xdg_toplevel.state,
// resizing), so a drag goes through `fitAspect` instead.
//
// A proposal that moved both sides or neither is fitted inside, as `fitAspect`
// does. A side never reaches zero, and one that would pass what a u32 holds is
// held at it.
pub fn fitRequest(current: Extent2D, proposed: Extent2D, aspect: Aspect) Extent2D {
    if (aspect.width == 0 or aspect.height == 0) return proposed;
    const wider = proposed.width != current.width;
    const taller = proposed.height != current.height;
    if (wider == taller) return fitAspect(proposed, aspect);

    const limit = std.math.maxInt(u32);
    // Both products fit: a u32 by a u31.
    if (wider) return .{
        .width = proposed.width,
        .height = @intCast(@min(limit, @max(1, @as(u64, proposed.width) * aspect.height / aspect.width))),
    };
    return .{
        .width = @intCast(@min(limit, @max(1, @as(u64, proposed.height) * aspect.width / aspect.height))),
        .height = proposed.height,
    };
}

// Where a layer surface sits in the output's stack, bottom-most first. Ordinary
// windows are typically drawn between `bottom` and `top`
// (wlr-layer-shell-unstable-v1.xml, zwlr_layer_shell_v1.layer).
pub const Layer = enum { background, bottom, top, overlay };

// The output edges a layer surface is attached to.
//
// Two orthogonal edges name a corner. One edge centres the surface along it,
// and none centres it on the output (zwlr_layer_surface_v1.set_anchor).
pub const Edges = packed struct {
    top: bool = false,
    bottom: bool = false,
    left: bool = false,
    right: bool = false,
};

// Distances from the anchored edges, in logical units. A margin on an edge the
// surface is not anchored to has no effect (zwlr_layer_surface_v1.set_margin).
pub const Margins = struct {
    top: i32 = 0,
    right: i32 = 0,
    bottom: i32 = 0,
    left: i32 = 0,
};

// How a layer surface shares the output with whatever else wants its edge
// (zwlr_layer_surface_v1.set_exclusive_zone).
//
// A union rather than the protocol's signed integer, where zero and minus one
// are two different requests and every positive value is a third.
pub const ExclusiveZone = union(enum) {
    // Moved so that it does not cover a surface that reserved space. A
    // notification.
    yield,
    // Keeps this many logical units from the anchored edge clear of ordinary
    // windows, margin included. A bar. The compositor honours it only for a
    // surface anchored to one edge, or to one edge and both edges
    // perpendicular to it.
    reserve: u31,
    // Neither moved nor reserving: extends to the edges it is anchored to,
    // under or over whatever reserved them. A wallpaper.
    ignore,
};

// Whether a layer surface takes the keyboard
// (zwlr_layer_surface_v1.keyboard_interactivity).
pub const KeyboardFocus = enum {
    // Never focused. Pointer events still arrive.
    none,
    // On `top` and `overlay`, holds the keyboard for as long as it is the
    // top-most surface asking. On the two layers below, the compositor may
    // treat it like a window. A launcher or a password prompt.
    exclusive,
    // Focused and unfocused the way a window is.
    on_demand,
};

// A rectangle of a surface, in its logical units from its top left corner.
pub const LogicalRect = struct {
    x: i32,
    y: i32,
    width: u31,
    height: u31,
};

// Where on a surface the pointer and touch reach it. Outside it they go to the
// surface below, as if this one were not there (wayland.xml,
// wl_surface.set_input_region).
pub const InputRegion = union(enum) {
    // The whole surface, which is what a surface starts with.
    whole,
    // Nowhere. The surface is only seen: a wallpaper, which would otherwise
    // be woken by every motion over the desktop.
    none,
    // The union of these rectangles, such as a picture drawn on a transparent
    // window, whose empty margins should not take clicks meant for what shows
    // through them. Parts outside the surface are ignored. Copied when it is
    // sent, so the slice need not outlive the call.
    //
    // The compositor tests a point against each rectangle in turn (smithay
    // 0.7, RegionAttributes::contains), so a shape that is not a rectangle is
    // better approximated by a few strips than traced pixel by pixel.
    rects: []const LogicalRect,
};

// What a layer surface is opened with.
//
// It lands on the output the compositor chooses, which the protocol describes
// as generally the one the user most recently interacted with
// (zwlr_layer_shell_v1.get_layer_surface).
pub const LayerOptions = struct {
    layer: Layer,
    // What the surface is for, such as "bar" or "launcher".
    namespace: [:0]const u8,
    anchor: Edges,
    // Logical size. Zero on an axis leaves that axis to the compositor and
    // requires both edges of the axis to be anchored; the assigned size
    // arrives as the first SurfaceMetrics, as a window's does.
    size: Extent2D,
    exclusive: ExclusiveZone = .yield,
    margin: Margins = .{},
    keyboard: KeyboardFocus = .none,
    input: InputRegion = .whole,

    pub fn validate(self: LayerOptions) error{InvalidLayerSize}!void {
        return validateLayerSize(self.size, self.anchor);
    }
};

// A zero axis without both of its edges is a protocol error
// (zwlr_layer_surface_v1.set_size), and a protocol error ends the connection
// for every surface of the process. Refused here instead, at creation and at
// every later change of size.
pub fn validateLayerSize(size: Extent2D, anchor: Edges) error{InvalidLayerSize}!void {
    if (size.width == 0 and !(anchor.left and anchor.right))
        return error.InvalidLayerSize;
    if (size.height == 0 and !(anchor.top and anchor.bottom))
        return error.InvalidLayerSize;
}

// A picture `showPixels` takes is one u32 per pixel. The memory it goes into is
// sized by a signed 32-bit integer (wayland.xml, wl_shm.create_pool), so a
// picture of more than 2 GiB cannot be shared, and a protocol error ends the
// connection for every surface of the process. Refused here instead, with a
// length that does not match the extent.
pub fn validatePixels(extent: Extent2D, len: usize) error{InvalidPixels}!void {
    const count = @as(u64, extent.width) * extent.height;
    if (count == 0 or count != len) return error.InvalidPixels;
    if (count > std.math.maxInt(i32) / 4) return error.InvalidPixels;
}

// A point of a rectangle, or the direction from a point a popup extends in:
// the centre, the middle of an edge, or a corner (xdg-shell.xml,
// xdg_positioner.set_anchor and set_gravity, where `none` is the centre).
pub const Placement = enum { centre, top, bottom, left, right, top_left, bottom_left, top_right, bottom_right };

// What the compositor may do to a popup that would not fit where it was put,
// such as partly off the output. Combined, they apply in the order flip,
// slide, resize (xdg-shell.xml, xdg_positioner.constraint_adjustment).
pub const PopupAdjustment = packed struct {
    // Moved along the axis until it fits.
    slide_x: bool = false,
    slide_y: bool = false,
    // Anchor and gravity mirrored on the axis, kept only if that fits.
    flip_x: bool = false,
    flip_y: bool = false,
    // Shrunk on the axis. The new size arrives as SurfaceMetrics.
    resize_x: bool = false,
    resize_y: bool = false,
};

// What a popup is opened with: a rectangle of its parent, the point of that
// rectangle it hangs from, and which way from that point it extends
// (xdg-shell.xml, xdg_positioner). Where it lands is the compositor's answer,
// and only the size comes back.
pub const PopupOptions = struct {
    rect: LogicalRect,
    anchor: Placement,
    gravity: Placement,
    // Logical size. Neither axis may be zero.
    size: Extent2D,
    // Logical units added to the position the rule gives.
    offset: [2]i32 = .{ 0, 0 },
    adjustment: PopupAdjustment = .{ .slide_x = true, .slide_y = true },
    // An explicit grab: the user dismisses the popup by clicking outside the
    // process's surfaces or by the keyboard, a click on another of them is
    // delivered to it as usual, and the popup holds the keyboard until then
    // (xdg-shell.xml, xdg_popup.grab). It quotes the serial of the last
    // button or key press on the seat, so it is to be asked for in answer to
    // one. A compositor that refuses it dismisses the popup at once, which
    // arrives as `shouldClose`.
    grab: bool = true,

    // A protocol error ends the connection for every surface of the process,
    // so what would raise one is refused here instead. A zero size is
    // invalid_input (xdg-shell.xml, xdg_positioner.set_size). A zero side of
    // the rectangle leaves the positioner incomplete, which is
    // invalid_positioner (xdg_positioner), and smithay 0.7 already answers
    // the set_anchor_rect itself with invalid_input
    // (src/wayland/shell/xdg/handlers/positioner.rs).
    pub fn validate(self: PopupOptions) error{InvalidPopupSize}!void {
        if (self.size.width == 0 or self.size.height == 0) return error.InvalidPopupSize;
        if (self.rect.width == 0 or self.rect.height == 0) return error.InvalidPopupSize;
    }
};

// How many outputs are followed at once. A laptop docked to two monitors has
// three; the rest is slack. An output announced past this is not followed,
// and says so in the log.
pub const max_outputs = 8;

// The longest output name kept. The protocol sets no limit, and the ones
// compositors send are a few bytes ("eDP-1", "HDMI-A-1"). A longer one is
// kept as no name at all rather than cut, because a cut name could equal
// another output's.
pub const max_output_name = 32;

// This process's number for an output, given when the compositor announces
// it and never given to another while the platform lives. The compositor's
// own number for the global is unique only among those present (wayland.xml,
// wl_registry.bind), so a monitor unplugged and another plugged in could be
// taken for one if that were used.
pub const OutputId = enum(u32) { _ };

// A monitor the desktop is shown on.
pub const Output = struct {
    id: OutputId,
    name_bytes: [max_output_name]u8 = undefined,
    name_len: u8 = 0,

    // The compositor's name for it, such as "eDP-1", unique among the outputs
    // present and not promised to last past the compositor's run
    // (wayland.xml, wl_output.name). Empty until the compositor has said it,
    // and always against a compositor below version 4 of wl_output, which
    // has no such event.
    pub fn name(self: *const Output) []const u8 {
        return self.name_bytes[0..self.name_len];
    }
};

// Where this process's session lock stands (ext-session-lock-v1.xml).
pub const SessionLock = enum {
    // None asked for, or the last one let go.
    none,
    // Asked for, and the compositor has not answered yet. It may wait for a
    // lock surface on every output before it answers, up to a limit of its
    // own (ext_session_lock_v1).
    pending,
    // Every output shows a lock surface or a blank, the rest of the desktop
    // is hidden and takes no input, and this lasts until `unlockSession`.
    // The compositor answers so only after a locked frame has been presented
    // on every output (ext_session_lock_v1.locked), so this is the moment a
    // sleep may go ahead.
    locked,
    // The compositor refused the lock, because another client holds one, or
    // ended it by a way of unlocking of its own (ext_session_lock_v1.finished).
    // Lock surfaces are no longer shown. `unlockSession` lets it go.
    finished,
};

// `disabled` is pointer capture: the cursor is hidden and its position becomes
// unbounded, which is what gameplay camera control reads.
pub const CursorMode = enum { normal, disabled };

pub const InitError = error{PlatformUnavailable};
pub const CreateWindowError = error{WindowCreationFailed};
pub const CreateLayerSurfaceError = error{
    // The compositor does not offer the layer shell. An ordinary answer on a
    // desktop that draws its own panels.
    LayerShellUnavailable,
    InvalidLayerSize,
    WindowCreationFailed,
};
pub const CreatePopupError = error{
    InvalidPopupSize,
    WindowCreationFailed,
};
pub const ResizePopupError = error{
    InvalidPopupSize,
    // The compositor's xdg-shell is older than version 3, which has no way
    // to place a mapped popup again (xdg-shell.xml, xdg_popup.reposition).
    Unsupported,
    // libwayland made no positioner, as when it is out of memory.
    ResizeFailed,
};
pub const SessionLockError = error{
    // The compositor does not offer ext-session-lock-v1.
    SessionLockUnavailable,
    // This process has a lock that is not let go: pending, locked or
    // finished. A second one would be refused by the compositor in any case
    // (ext_session_lock_v1.finished).
    AlreadyLocking,
    // The client library could not allocate the lock object.
    SessionLockFailed,
};
pub const UnlockSessionError = error{
    // The compositor has not answered yet. A lock that has been answered
    // `locked` may only go by unlocking, and destroying it is then a protocol
    // error (ext_session_lock_v1.destroy). The answer may already be on its
    // way, so a pending lock cannot be withdrawn safely, and is let go once
    // it is `locked` or `finished`.
    LockPending,
};
pub const CreateLockSurfaceError = error{
    // The lock is `none` or `finished`.
    NotLocking,
    // No output present has this id.
    UnknownOutput,
    // The output already has a surface of this lock, which is a protocol
    // error (ext_session_lock_v1.error.duplicate_output).
    DuplicateOutput,
    WindowCreationFailed,
};
pub const CursorModeError = error{CursorModeUnavailable};
// The client library could not allocate the region object.
pub const InputRegionError = error{InputRegionFailed};
pub const ShowClearError = error{
    // As for `showPixels`.
    Unconfigured,
    SharedMemoryFailed,
    // The compositor offers no viewport, without which one pixel cannot be
    // stretched over the surface (viewporter.xml).
    NoViewport,
};
pub const ShowPixelsError = error{
    // Not one pixel for each of `extent`, or more than can be shared.
    InvalidPixels,
    // The compositor has not configured the surface, and a buffer attached
    // before the first configure is a protocol error (xdg-shell.xml,
    // xdg_surface.error.unconfigured_buffer; wlr-layer-shell-unstable-v1.xml,
    // zwlr_layer_shell_v1.get_layer_surface).
    Unconfigured,
    // Not the surface's framebuffer extent. A SurfaceMetrics carrying the one
    // to draw at is on its way or already in the batch.
    StaleExtent,
    // The compositor offers no shared memory, or the memory could not be
    // made or handed over.
    SharedMemoryFailed,
};
pub const RequestFrameError = error{
    // Before captureInput, where the window's address may still move and
    // nothing could be told of the answer.
    NotCaptured,
    // The client library could not allocate the callback object.
    FrameRequestFailed,
};

pub const ClipboardError = error{
    // Nothing on the clipboard, or nothing on it that is text. An ordinary
    // answer rather than a fault: pasting from an empty clipboard is a thing
    // users do.
    ClipboardUnavailable,

    // More text than the buffer takes. Copied whole or not at all, because
    // half a paste is not a smaller one.
    ClipboardTooLarge,
};

// The windowing library is process-global state, so it gets exactly one owner
// and windows are created from it. Windows must be closed before this is.
pub const Platform = struct {
    impl: backend.Platform,

    pub fn init() InitError!Platform {
        return .{ .impl = try backend.Platform.init() };
    }

    pub fn deinit(self: *Platform) void {
        self.impl.deinit();
    }

    // The connection every window of this process shares.
    //
    // On the platform rather than on a window because that is what makes it
    // useful: a graphics backend chooses its device from this, once, before any
    // window exists, and every surface opened afterwards presents on that same
    // device. Taking it from the first window instead would let whichever
    // window happened to open first decide for the rest.
    pub fn nativeDisplay(self: *Platform) NativeDisplay {
        return self.impl.nativeDisplay();
    }

    pub fn createWindow(self: *Platform, options: WindowOptions) CreateWindowError!Window {
        return .{ .impl = try self.impl.createWindow(options) };
    }

    // A surface the compositor places as part of the desktop rather than as a
    // window: a bar, a launcher, a notification.
    //
    // It is a Window. Events, metrics, native handles and the clipboard are a
    // surface's and do not depend on its role. `setFullscreen` is the one
    // method that names a role, and a layer surface ignores it.
    //
    // Only a backend whose desktop has such a thing declares this, so calling
    // it on another target does not compile.
    pub fn createLayerSurface(self: *Platform, options: LayerOptions) CreateLayerSurfaceError!Window {
        try options.validate();
        return .{ .impl = try self.impl.createLayerSurface(options) };
    }

    // A short-lived surface placed against `parent`: a menu, a panel opened
    // from a bar. The parent is a window, a layer surface or another popup,
    // and has been shown.
    //
    // It is a Window like the others. The compositor ends it by dismissing
    // it, which is `shouldClose`, and the caller ends it with `deinit`. A
    // popup goes before its parent, and of two popups on one parent the
    // later goes first (xdg-shell.xml, xdg_popup.destroy).
    //
    // Only a backend whose desktop has such a thing declares this, so calling
    // it on another target does not compile.
    pub fn createPopup(self: *Platform, parent: *Window, options: PopupOptions) CreatePopupError!Window {
        try options.validate();
        return .{ .impl = try self.impl.createPopup(&parent.impl, options) };
    }

    // The outputs present, in the order they were announced. Their names
    // point into the platform and hold until the next wait.
    //
    // Outputs come and go only inside a wait, and nothing reports it. An
    // application that keeps something per output, such as a lock surface,
    // compares this with what it keeps after each wait, which costs nothing
    // next to the wait itself at these counts: at most `max_outputs` ids.
    // A change counter or an event would be API for that comparison alone,
    // and the Input ring is a window's, which an output belongs to none of.
    //
    // Only a backend whose desktop has such a thing declares this, so calling
    // it on another target does not compile.
    pub fn outputs(self: *Platform) []const Output {
        return self.impl.outputs();
    }

    // Asks the compositor to lock the session. Its answer arrives inside a
    // later wait, as `sessionLock` turning `locked` or `finished`.
    //
    // Lock surfaces are to be made at once, one per output
    // (`createLockSurface`), and drawn: a compositor may hold its answer
    // until each output has one, and blanks the outputs without them when it
    // stops waiting (ext_session_lock_v1). An output announced while the lock
    // stands is to get one as well.
    //
    // If this process ends while locked, the session stays locked: the
    // compositor must not unlock it (ext_session_lock_v1). Whether another
    // client may take the lock over is the compositor's policy.
    //
    // Only a backend whose desktop has such a thing declares this, so calling
    // it on another target does not compile.
    pub fn lockSession(self: *Platform) SessionLockError!void {
        return self.impl.lockSession();
    }

    pub fn sessionLock(self: *Platform) SessionLock {
        return self.impl.sessionLock();
    }

    // Lets the lock go: unlocks the session when it is `locked`, and only
    // forgets it when it is `finished`. Nothing happens at `none`.
    //
    // An unlock is followed by a round trip, so it has reached the compositor
    // by the time this returns: whatever comes after, a protocol error that
    // ends the connection or the process ending, cannot leave the session
    // locked (ext_session_lock_v1.unlock_and_destroy).
    //
    // Lock surfaces go after this, not before. One destroyed while the
    // session is locked leaves a solid colour on its output
    // (ext_session_lock_surface_v1.destroy).
    //
    // Only a backend whose desktop has such a thing declares this, so calling
    // it on another target does not compile.
    pub fn unlockSession(self: *Platform) UnlockSessionError!void {
        return self.impl.unlockSession();
    }

    // The surface `output` shows while the session is locked, made while the
    // lock is `pending` or `locked`.
    //
    // It is a Window. Its size is the compositor's and exact: it arrives as
    // SurfaceMetrics, and a frame presented at another size after it is a
    // protocol error that ends the connection
    // (ext_session_lock_surface_v1.configure). It has no anchors, size or
    // keyboard setting of its own, so the methods for those ignore it, and
    // the compositor gives the keyboard to the lock surfaces as it sees fit.
    //
    // When `outputs` no longer has `output`, the window is to be destroyed
    // at once (ext_session_lock_surface_v1.destroy recommends it). Otherwise
    // it goes after `unlockSession`.
    //
    // Only a backend whose desktop has such a thing declares this, so calling
    // it on another target does not compile.
    pub fn createLockSurface(self: *Platform, output: OutputId) CreateLockSurfaceError!Window {
        return .{ .impl = try self.impl.createLockSurface(output) };
    }

    // SIGTERM or SIGINT arrived since `init`, read by the last wait. Every
    // window's `shouldClose` reports it too, so a loop that ends on its window
    // needs nothing else; this is for a process to ask without one. A second
    // signal ends the process with the default action.
    pub fn terminationRequested(self: *const Platform) bool {
        return self.impl.terminationRequested();
    }

    // Drains pending events into the ring. Returns without waiting.
    pub fn pollEvents(self: *Platform) void {
        self.impl.pollEvents();
    }

    // Sleeps until an event arrives. This is where "idle = sleep, never poll"
    // is actually enforced. It is used while minimized, where rendering is
    // paused and there is nothing to do.
    pub fn waitEvents(self: *Platform) void {
        self.impl.waitEvents();
    }

    pub fn waitEventsTimeout(self: *Platform, seconds: f64) void {
        self.impl.waitEventsTimeout(seconds);
    }

    // The same sleep, ended as well by any of the application's own
    // descriptors becoming ready: a socket to a service, a pipe from a child.
    // An application that has such a thing must not sleep anywhere else, or
    // one of the two goes unanswered while it waits on the other.
    //
    // `seconds` is the longest the wait may last, and null is no limit. Each
    // source's `ready` says on return what woke it, and all of them are clear
    // when it was the platform's own events or the time.
    //
    // `slots` is where the wait is assembled, the caller's so that it sizes
    // it for the sources it has: `waitSlots(sources.len)` of them. Only a
    // backend whose system waits on descriptors declares this, so calling it
    // on another target does not compile.
    pub fn waitEventsWith(self: *Platform, seconds: ?f64, sources: []WaitSource, slots: []WaitSlot) void {
        self.impl.waitEventsWith(seconds, sources, slots);
    }
};

// One descriptor's place in a wait: the platform's own take `own_slots`, and
// each source one more.
pub const WaitSlot = backend.WaitSlot;

pub fn waitSlots(sources: usize) usize {
    return sources + backend.own_slots;
}

pub const WaitSource = struct {
    fd: std.posix.fd_t,
    read: bool = true,
    // For a descriptor with bytes waiting to be sent, until they are.
    write: bool = false,
    // Written by the wait.
    ready: Ready = .{},

    pub const Ready = struct {
        read: bool = false,
        write: bool = false,
        // The far end is gone or the descriptor is not one. Reported whether
        // or not it was asked for.
        closed: bool = false,
    };
};

// A window has no size until the first SurfaceMetrics event. Create, capture
// input, pump once, then read it from the batch. The event carries extent,
// scale and generation atomically, which a separate accessor cannot.
pub const Window = struct {
    impl: backend.Window,

    pub fn deinit(self: *Window) void {
        self.impl.deinit();
    }

    pub fn shouldClose(self: *Window) bool {
        return self.impl.shouldClose();
    }

    pub fn nativeHandles(self: *Window) NativeHandles {
        return self.impl.nativeHandles();
    }

    // Routes this window's events into `input` and submits the first
    // SurfaceMetrics, so a batch is available after the first pump.
    pub fn captureInput(self: *Window, input: *Input) void {
        self.impl.captureInput(input);
    }

    pub fn releaseInput(self: *Window) void {
        self.impl.releaseInput();
    }

    // Pointer ownership is the caller's choice, never the platform's.
    pub fn setCursorMode(self: *Window, mode: CursorMode) CursorModeError!void {
        return self.impl.setCursorMode(mode);
    }

    // Asks for the window to cover its whole output, or to go back to what it
    // was. A request, like the preferred size: the new size arrives as a
    // SurfaceMetrics event, and a compositor is free to refuse
    // (xdg-shell.xml, xdg_toplevel.set_fullscreen). The window keeps its
    // surface and its swapchain is recreated for the new extent, so this is
    // never an exclusive mode change of the display.
    pub fn setFullscreen(self: *Window, fullscreen: bool) void {
        self.impl.setFullscreen(fullscreen);
    }

    // Changes whether a layer surface takes the keyboard, which
    // `LayerOptions.keyboard` set when it was created
    // (wlr-layer-shell-unstable-v1.xml,
    // zwlr_layer_surface_v1.set_keyboard_interactivity).
    //
    // The state is double-buffered, and this commits it at once rather than
    // with the next frame, so it is in effect for whatever is asked of the
    // compositor after it. A popup's grab is the reason: niri 26.04 gave the
    // keyboard to a grabbing popup of a layer surface while the surface was
    // `on_demand`, and not while it was `none` (measured). The commit also
    // carries anything else pending on the
    // surface, such as the size of a configure whose frame has not been drawn
    // yet, which then shows the old picture at the new size until it is.
    //
    // A window, a popup or a lock surface has no such state, and ignores
    // this. Only a backend whose desktop has layer surfaces declares it, so
    // calling it on another target does not compile.
    pub fn setKeyboardFocus(self: *Window, focus: KeyboardFocus) void {
        self.impl.setKeyboardFocus(focus);
    }

    // Changes a layer surface's size and exclusive zone, which `LayerOptions`
    // set when it was created. The size is checked against the anchors the
    // surface was created with, as at creation, and nothing changes when it
    // is refused.
    //
    // Both are double-buffered (wlr-layer-shell-unstable-v1.xml,
    // zwlr_layer_surface_v1.set_size and set_exclusive_zone), and this commits
    // them at once, as `setKeyboardFocus` does and with the same caveat about
    // other pending state. The size the compositor then assigns arrives as
    // SurfaceMetrics, through the configure that answers the commit.
    //
    // A window, a popup or a lock surface has no such state, and ignores
    // this. Only a backend whose desktop has layer surfaces declares it, so
    // calling it on another target does not compile.
    pub fn setLayerSize(self: *Window, size: Extent2D, exclusive: ExclusiveZone) error{InvalidLayerSize}!void {
        return self.impl.setLayerSize(size, exclusive);
    }

    // Moves a layer surface by giving it new margins, which are the distances
    // from the anchored edges it was created with. The compositor places the
    // surface again at the next commit
    // (wlr-layer-shell-unstable-v1.xml, zwlr_layer_surface_v1.set_margin), and
    // this commits at once, as `setLayerSize` does and with the same caveat
    // about other pending state. A margin on an edge the surface is not
    // anchored to has no effect.
    //
    // A window, a popup or a lock surface has no such state, and ignores
    // this. Only a backend whose desktop has layer surfaces declares it.
    pub fn setLayerMargin(self: *Window, margin: Margins) void {
        self.impl.setLayerMargin(margin);
    }

    // Where the compositor put a popup, in logical units relative to its
    // parent's window geometry, as the last configure applied said
    // (xdg-shell.xml, xdg_popup.configure). Null before the first, and for a
    // window, a layer surface or a lock surface.
    pub fn popupPlace(self: *const Window) ?[2]i32 {
        return self.impl.popupPlace();
    }

    // Asks for a popup of `size`, placed by the rules it was created with.
    // The compositor answers with the size it gives, which arrives as
    // SurfaceMetrics as the first did, and it may skip all but the last of
    // several asked for at once (xdg-shell.xml, xdg_popup.reposition). A
    // window, a layer surface or a lock surface ignores this.
    pub fn resizePopup(self: *Window, size: Extent2D) ResizePopupError!void {
        return self.impl.resizePopup(size);
    }

    // Changes where the pointer and touch reach the surface, for a window, a
    // layer surface or a popup alike: the region is the surface's, not its
    // role's.
    //
    // This does not commit. The region is double-buffered (wayland.xml,
    // wl_surface.set_input_region), and so is the picture: a presented buffer
    // takes effect at a commit (wl_surface.attach). A region set before the
    // frame that draws its shape is presented therefore changes with that
    // frame, never one frame ahead of the picture or behind it. A surface that
    // presents nothing afterwards keeps the old region until something else
    // commits.
    //
    // Only a backend whose desktop has such a thing declares this, so calling
    // it on another target does not compile.
    pub fn setInputRegion(self: *Window, region: InputRegion) InputRegionError!void {
        return self.impl.setInputRegion(region);
    }

    // Changes the proportions a window keeps, or lets them go with null, as
    // `WindowOptions.aspect` set them when it was created.
    //
    // A floating window takes them at once: its size is fitted to them, and
    // the new size arrives as SurfaceMetrics, to be drawn and so committed
    // with the next frame. A size it was never offered is the client's to
    // choose while it floats, since the compositor's own is a hint
    // (xdg-shell.xml, xdg_toplevel.configure). Otherwise they wait for the
    // window to float again.
    //
    // A layer surface, a popup or a lock surface has its size from its
    // anchors, its positioner or its output, and ignores this. Only a
    // backend whose desktop has such a thing declares it, so calling it on
    // another target does not compile.
    pub fn setAspect(self: *Window, aspect: ?Aspect) void {
        self.impl.setAspect(aspect);
    }

    // The size the compositor recommends a toplevel stay within, in logical
    // units: for example the output less its panels, so that a window made to
    // it fits the screen (xdg-shell.xml, xdg_toplevel.configure_bounds). Null
    // until the compositor has said, which is with the first configure, so
    // after the first `SurfaceMetrics`, and for any surface that is not a
    // toplevel. It may change, and a new one comes with a configure.
    pub fn bounds(self: *const Window) ?Extent2D {
        return self.impl.bounds();
    }

    // Takes `size`, fitted to the window's proportions, as the size of a window
    // that floats, in logical units. Its effect and its limits are those of
    // `setAspect`: the new size arrives as SurfaceMetrics, to be drawn and so
    // committed with the next frame; a window that does not float waits for
    // the compositor's size; and a layer surface, a popup or a lock surface has
    // its size from elsewhere and ignores this. Before the first configure it
    // is what the compositor's answer falls back to when it leaves the size to
    // the client (xdg-shell.xml, xdg_toplevel.configure). Only a backend whose
    // desktop has such a thing declares it, so calling it on another target
    // does not compile.
    pub fn setSize(self: *Window, size: Extent2D) void {
        self.impl.setSize(size);
    }

    // Changes the size `WindowOptions.min_size` set, or lets it go with null.
    // It takes effect with the next commit (xdg-shell.xml,
    // xdg_toplevel.set_min_size), so with the next frame drawn. Only a
    // toplevel has one; any other surface ignores this. Only a backend whose
    // desktop has such a thing declares it, so calling it on another target
    // does not compile.
    pub fn setMinSize(self: *Window, size: ?Extent2D) void {
        self.impl.setMinSize(size);
    }

    // Makes `pixels` the surface's content, for a surface no graphics device
    // presents to: a wallpaper, drawn once and then left alone.
    //
    // One u32 per pixel, 0xXXRRGGBB with the top byte ignored, so the surface
    // is opaque. Rows run top to bottom with nothing between them, and
    // `extent` is the framebuffer extent of the latest SurfaceMetrics.
    //
    // The pixels are copied into memory shared with the compositor, and this
    // process lets go of it before returning: a buffer whose memory is never
    // written again may be given up before the compositor is done with it
    // (wayland.xml, wl_surface.attach). What the picture costs from then on
    // is the compositor's.
    //
    // A surface takes its content either from this or from a graphics device,
    // never both: each attaches buffers of its own, and the commit last made
    // decides which one shows.
    //
    // Only a backend whose desktop shares memory with its compositor declares
    // this, so calling it on another target does not compile.
    pub fn showPixels(self: *Window, extent: Extent2D, pixels: []const u32) ShowPixelsError!void {
        try validatePixels(extent, pixels.len);
        return self.impl.showPixels(extent, pixels);
    }

    // Shows nothing over the whole surface: one transparent pixel stretched
    // across it, which costs four bytes whatever the surface's size. A
    // surface that is only there to take the pointer, such as one that
    // catches clicks outside a panel, shows this. As with `showPixels`, a
    // surface takes its content from this or from a graphics device, never
    // both, and only a backend whose desktop shares memory with its
    // compositor declares it.
    pub fn showClear(self: *Window) ShowClearError!void {
        return self.impl.showClear();
    }

    // Asks the compositor to say when it is a good time to draw the next
    // frame, which is how an animation is paced: request, present, and draw
    // again once `framePending` turns false.
    //
    // The request takes effect with the next commit (wayland.xml,
    // wl_surface.frame), which is the one the frame presented after this
    // makes. Nothing is committed here, so a request with no frame after it
    // waits for whatever commits next.
    //
    // A compositor should not answer while the surface is not visible (the
    // same request's description), so a pending request can last as long as
    // the surface stays hidden. Anything that must be drawn regardless is
    // drawn without waiting for it. A request made while one is pending adds
    // nothing and is not an error.
    //
    // Only a backend whose desktop paces frames this way declares it, so
    // calling it on another target does not compile.
    pub fn requestFrame(self: *Window) RequestFrameError!void {
        return self.impl.requestFrame();
    }

    // Whether a `requestFrame` is still waiting for its answer.
    pub fn framePending(self: *const Window) bool {
        return self.impl.framePending();
    }

    // The clipboard's text, copied into `buffer`.
    //
    // Copied and not borrowed. On Wayland the program that owns the selection
    // writes it into a pipe and the reader takes it until end of file
    // (wayland.xml, wl_data_offer.receive), and the backend reads it straight
    // into the buffer the caller sized.
    //
    // A window's method because a selection belongs to a seat, and the window
    // is what a backend has that names one.
    pub fn clipboardText(self: *Window, buffer: []u8) ClipboardError![]const u8 {
        return self.impl.clipboardText(buffer);
    }

    // Puts `text` on the clipboard, and cannot report whether anybody took it:
    // a selection is offered rather than handed over, and the offer is all the
    // owner ever knows about.
    //
    // The sentinel is the C boundary's, which takes a `const char*`. It is the
    // caller's to provide because this module allocates nothing.
    pub fn setClipboardText(self: *Window, text: [:0]const u8) void {
        self.impl.setClipboardText(text);
    }
};

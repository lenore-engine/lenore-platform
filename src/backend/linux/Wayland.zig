const std = @import("std");
const builtin = @import("builtin");
const linux = std.os.linux;
const window = @import("../../window.zig");
const Input = @import("../../input.zig").Input;
const Extent2D = @import("../../types.zig").Extent2D;

const client = @import("wl/client.zig");
const wl = @import("wl/protocol/wayland.zig");
const xdg = @import("wl/protocol/xdg_shell.zig");
const zxdg = @import("wl/protocol/xdg_decoration_unstable_v1.zig");
const wp_viewporter = @import("wl/protocol/viewporter.zig");
const wp_fractional_scale = @import("wl/protocol/fractional_scale_v1.zig");
const zwp_constraints = @import("wl/protocol/pointer_constraints_unstable_v1.zig");
const zwp_relative = @import("wl/protocol/relative_pointer_unstable_v1.zig");
const zwp_gestures = @import("wl/protocol/pointer_gestures_unstable_v1.zig");
const wp_cursor = @import("wl/protocol/cursor_shape_v1.zig");
const zwlr = @import("wl/protocol/wlr_layer_shell_unstable_v1.zig");
const ext_lock = @import("wl/protocol/ext_session_lock_v1.zig");
const Outputs = @import("wl/outputs.zig").Outputs;
const session_lock = @import("wl/session_lock.zig");
const seat_module = @import("wl/seat.zig");
const clipboard = @import("wl/clipboard.zig");
const termination = @import("termination.zig");

// Native Wayland backend.
//
// A connection, its surfaces, and one seat. A surface is a toplevel, a layer
// surface, a popup or a lock surface, and each way its configure sequence
// turns into SurfaceMetrics here; everything a person operates lives in
// wl/seat.zig, which routes by surface back into the window that owns it.
// The outputs and the session lock keep their state in wl/outputs.zig and
// wl/session_lock.zig.
//
// Two lifetimes decide the shape of everything below, and both come from the
// contract in window.zig rather than from Wayland.
//
// Platform is returned by value from init, so nothing created there may hold a
// pointer to it. The connection therefore lives in one allocation that the
// handle points at, and every listener registered at startup is given that
// pointer.
//
// Window is returned by value too, and copied into wherever the caller keeps
// it. Its listeners are registered in captureInput instead, which the contract
// already defines as the point where a window starts producing events and which
// receives the window at the address it will keep. The invariant that buys is
// that a Window must not be moved after captureInput: libwayland holds the
// address until the proxies are destroyed.

// Fractional scale arrives as the numerator of a fraction over 120
// (fractional-scale-v1.xml, wp_fractional_scale_v1.preferred_scale). Integer
// buffer scale is stored in the same unit so that one field answers both paths.
const scale_denominator = 120;

// Two things here outlive the call that makes them: the connection, for the
// reason above, and the clipboard's copy of whatever this program last offered,
// because the compositor asks for the bytes long afterwards.
const allocator = std.heap.c_allocator;

// The compositor answers the first commit on a surface that has a role with a
// configure, so one round trip is what this costs in practice. The second is
// slack; past it the window runs at the size the caller asked for and says so.
const configure_round_trips = 2;

// A wait is a poll(2) set.
pub const WaitSlot = linux.pollfd;
// The compositor's socket and the termination pipe.
pub const own_slots = 2;

pub const Connection = struct {
    display: *wl.Display,
    registry: *wl.Registry,

    compositor: ?*wl.Compositor = null,
    wm_base: ?*xdg.WmBase = null,
    viewporter: ?*wp_viewporter.Viewporter = null,
    fractional_scales: ?*wp_fractional_scale.FractionalScaleManagerV1 = null,
    decorations: ?*zxdg.DecorationManagerV1 = null,
    constraints: ?*zwp_constraints.PointerConstraintsV1 = null,
    relative_pointers: ?*zwp_relative.RelativePointerManagerV1 = null,
    gestures: ?*zwp_gestures.PointerGesturesV1 = null,
    cursor_shapes: ?*wp_cursor.CursorShapeManagerV1 = null,
    data_devices: ?*wl.DataDeviceManager = null,
    layer_shell: ?*zwlr.ZwlrLayerShellV1 = null,
    shm: ?*wl.Shm = null,

    outputs: Outputs = .{},
    session_lock: session_lock.Lock = .{},

    // Bound during the registry sweep, then made into the seat below. The two
    // are separate because a seat listener needs the address the seat will keep
    // and that address is inside this allocation.
    seat_proxy: ?*wl.Seat = null,
    seat: ?seat_module.Seat = null,

    // Every window that has captured input, in no particular order. The seat
    // routes by wl_surface and this is what turns one back into a window.
    windows: ?*Window = null,

    // Latched on the first failed dispatch. Every later pump returns without
    // touching the socket and every window reports that it should close, which
    // is how a compositor going away ends the frame loop instead of spinning.
    lost: bool = false,

    fn bindGlobal(
        self: *Connection,
        comptime T: type,
        slot: *?*T,
        name: u32,
        interface: []const u8,
        advertised: u32,
    ) void {
        if (slot.* != null) return;
        if (!std.mem.eql(u8, interface, std.mem.span(T.interface.name))) return;

        // The lower of what the compositor offers and what these bindings were
        // generated from. Asking for more than either side knows is a protocol
        // error on the first request that needs the difference.
        const version = @min(advertised, T.generated_version);
        slot.* = self.registry.bind(name, T, version) catch |err| {
            std.log.warn("wayland: cannot bind {s} version {d}: {t}", .{ interface, version, err });
            return;
        };
    }

    pub fn windowOf(self: *Connection, surface: ?*wl.Surface) ?*Window {
        const target = surface orelse return null;
        var current = self.windows;
        while (current) |candidate| : (current = candidate.next) {
            if (candidate.surface == target) return candidate;
        }
        return null;
    }

    fn register(self: *Connection, target: *Window) void {
        if (self.windowOf(target.surface) != null) return;
        target.next = self.windows;
        self.windows = target;
    }

    fn unregister(self: *Connection, target: *Window) void {
        if (self.seat) |*seat| seat.forget(target);

        var link = &self.windows;
        while (link.*) |candidate| {
            if (candidate == target) {
                link.* = candidate.next;
                target.next = null;
                return;
            }
            link = &candidate.next;
        }
    }

    fn fail(self: *Connection) void {
        if (self.lost) return;
        self.lost = true;
        const why = client.failure(self.display);
        std.log.err(
            "wayland: connection lost (errno {d}); protocol error {d} on {?s} id {d}",
            .{ why.code, why.protocol_code, why.interface, why.object_id },
        );
    }
};

fn onRegistry(_: *wl.Registry, event: wl.Registry.Event, connection: *Connection) void {
    switch (event) {
        .global => |global| {
            const interface = std.mem.span(global.interface);
            connection.bindGlobal(wl.Compositor, &connection.compositor, global.name, interface, global.version);
            connection.bindGlobal(xdg.WmBase, &connection.wm_base, global.name, interface, global.version);
            connection.bindGlobal(wp_viewporter.Viewporter, &connection.viewporter, global.name, interface, global.version);
            connection.bindGlobal(
                wp_fractional_scale.FractionalScaleManagerV1,
                &connection.fractional_scales,
                global.name,
                interface,
                global.version,
            );
            connection.bindGlobal(zxdg.DecorationManagerV1, &connection.decorations, global.name, interface, global.version);
            connection.bindGlobal(wl.Seat, &connection.seat_proxy, global.name, interface, global.version);
            connection.bindGlobal(
                zwp_constraints.PointerConstraintsV1,
                &connection.constraints,
                global.name,
                interface,
                global.version,
            );
            connection.bindGlobal(
                zwp_relative.RelativePointerManagerV1,
                &connection.relative_pointers,
                global.name,
                interface,
                global.version,
            );
            connection.bindGlobal(
                zwp_gestures.PointerGesturesV1,
                &connection.gestures,
                global.name,
                interface,
                global.version,
            );
            connection.bindGlobal(
                wp_cursor.CursorShapeManagerV1,
                &connection.cursor_shapes,
                global.name,
                interface,
                global.version,
            );
            connection.bindGlobal(
                wl.DataDeviceManager,
                &connection.data_devices,
                global.name,
                interface,
                global.version,
            );
            connection.bindGlobal(zwlr.ZwlrLayerShellV1, &connection.layer_shell, global.name, interface, global.version);
            connection.bindGlobal(wl.Shm, &connection.shm, global.name, interface, global.version);
            connection.bindGlobal(
                ext_lock.ExtSessionLockManagerV1,
                &connection.session_lock.manager,
                global.name,
                interface,
                global.version,
            );
            if (std.mem.eql(u8, interface, std.mem.span(wl.Output.interface.name)))
                connection.outputs.add(connection.registry, global.name, global.version);
        },
        // Outputs come and go with monitors. Nothing else bound here is ever
        // removed by a compositor in practice, and reacting would mean
        // tearing down a live window. Such a global going away is noticed as
        // the protocol error on the next request.
        .global_remove => |removed| connection.outputs.remove(removed.name),
    }
}

// The compositor pings to check the client is alive and kills it if the pong
// does not come (xdg-shell.xml, xdg_wm_base.ping).
fn onWmBase(wm_base: *xdg.WmBase, event: xdg.WmBase.Event, _: *Connection) void {
    switch (event) {
        .ping => |ping| wm_base.pong(ping.serial),
    }
}

pub const Platform = struct {
    connection: *Connection,

    pub fn init() window.InitError!Platform {
        // Before any pipe exists: a clipboard write whose reader closed early
        // would otherwise end the process rather than answer EPIPE.
        clipboard.ignoreBrokenPipe();
        termination.install() catch return error.PlatformUnavailable;
        errdefer termination.uninstall();

        const display = client.connect(null) orelse {
            std.log.err("wayland: no compositor on $WAYLAND_DISPLAY", .{});
            return error.PlatformUnavailable;
        };
        errdefer client.disconnect(display);

        const connection = allocator.create(Connection) catch return error.PlatformUnavailable;
        errdefer allocator.destroy(connection);

        const registry = display.getRegistry() catch return error.PlatformUnavailable;
        connection.* = .{ .display = display, .registry = registry };
        registry.setListener(*Connection, onRegistry, connection);

        // One round trip: the globals are advertised and bound inside it, and
        // nothing here waits on an event from a bound object.
        _ = client.roundtrip(display) catch return error.PlatformUnavailable;

        const wm_base = connection.wm_base orelse {
            std.log.err("wayland: the compositor advertises no xdg_wm_base", .{});
            return error.PlatformUnavailable;
        };
        if (connection.compositor == null) {
            std.log.err("wayland: the compositor advertises no wl_compositor", .{});
            return error.PlatformUnavailable;
        }
        wm_base.setListener(*Connection, onWmBase, connection);

        if (connection.seat_proxy) |proxy| {
            connection.seat = .init(connection, proxy);
            seat_module.listen(&connection.seat.?, allocator);

            // A second round trip: the capabilities that say whether there is a
            // keyboard and a pointer are an event from the object the first one
            // bound, so they cannot have arrived in it.
            _ = client.roundtrip(display) catch return error.PlatformUnavailable;
        } else {
            std.log.warn("wayland: the compositor advertises no wl_seat; there is no input", .{});
        }

        if (connection.fractional_scales == null or connection.viewporter == null) {
            // Both or neither: a fractional scale is only exact when a viewport
            // maps the pixel buffer back onto the logical rectangle.
            connection.fractional_scales = null;
            connection.viewporter = null;
            std.log.info(
                "wayland: no fractional scale support; falling back to integer buffer scale",
                .{},
            );
        }
        return .{ .connection = connection };
    }

    pub fn deinit(self: *Platform) void {
        defer termination.uninstall();
        const connection = self.connection;
        if (connection.seat) |*seat| seat.deinit();
        connection.session_lock.deinit();
        connection.outputs.deinit();
        // wl_shm.release exists from version 2.
        if (connection.shm) |shm| {
            if (shm.proxy().version() >= wl.Shm.since.release)
                shm.release()
            else
                shm.proxy().destroy();
        }
        // The same versioned-destructor shape as the compositor below:
        // zwlr_layer_shell_v1.destroy exists from version 3.
        if (connection.layer_shell) |layer_shell| {
            if (layer_shell.proxy().version() >= zwlr.ZwlrLayerShellV1.since.destroy)
                layer_shell.destroy()
            else
                layer_shell.proxy().destroy();
        }
        if (connection.cursor_shapes) |shapes| shapes.destroy();
        if (connection.relative_pointers) |relative| relative.destroy();
        // zwp_pointer_gestures_v1.release exists from version 2.
        if (connection.gestures) |gestures| {
            if (gestures.proxy().version() >= zwp_gestures.PointerGesturesV1.since.release)
                gestures.release()
            else
                gestures.proxy().destroy();
        }
        if (connection.constraints) |constraints| constraints.destroy();
        if (connection.decorations) |decorations| decorations.destroy();
        if (connection.fractional_scales) |scales| scales.destroy();
        if (connection.viewporter) |viewporter| viewporter.destroy();
        if (connection.wm_base) |wm_base| wm_base.destroy();
        // A destructor request is itself versioned, and wl_compositor.release
        // only exists from version 7. Below it there is nothing to tell the
        // compositor and the proxy is simply dropped.
        if (connection.compositor) |compositor| {
            if (compositor.proxy().version() >= wl.Compositor.since.release)
                compositor.release()
            else
                compositor.proxy().destroy();
        }
        connection.registry.proxy().destroy();
        client.disconnect(connection.display);
        allocator.destroy(connection);
        self.* = undefined;
    }

    pub fn nativeDisplay(self: *Platform) window.NativeDisplay {
        return .{ .wayland = .{ .display = @ptrCast(self.connection.display) } };
    }

    pub fn createWindow(self: *Platform, options: window.WindowOptions) window.CreateWindowError!Window {
        // A window floats until a configure says otherwise, and a floating
        // window keeps its proportions from the first size it asks for.
        const preferred = if (options.aspect) |aspect| window.fitAspect(options.preferred, aspect) else options.preferred;
        const connection = self.connection;
        const compositor = connection.compositor orelse return error.WindowCreationFailed;
        const wm_base = connection.wm_base orelse return error.WindowCreationFailed;

        const surface = compositor.createSurface() catch return error.WindowCreationFailed;
        errdefer surface.destroy();

        const xdg_surface = wm_base.getXdgSurface(surface) catch return error.WindowCreationFailed;
        errdefer xdg_surface.destroy();

        const toplevel = xdg_surface.getToplevel() catch return error.WindowCreationFailed;
        errdefer toplevel.destroy();

        toplevel.setTitle(options.title);
        toplevel.setAppId(options.app_id);
        sendMinSize(toplevel, options.min_size);

        const decoration = decorate(connection, toplevel);
        errdefer if (decoration) |d| d.destroy();

        const scaling: Scaling = .init(connection, surface);

        return .{
            .connection = connection,
            .surface = surface,
            .role = .{ .toplevel = .{
                .xdg_surface = xdg_surface,
                .toplevel = toplevel,
                .decoration = decoration,
            } },
            .viewport = scaling.viewport,
            .fractional_scale = scaling.fractional_scale,
            .aspect = options.aspect,
            .preferred = preferred,
            .proposed = preferred,
            .logical = preferred,
            .pending_logical = preferred,
        };
    }

    pub fn createLayerSurface(
        self: *Platform,
        options: window.LayerOptions,
    ) window.CreateLayerSurfaceError!Window {
        const connection = self.connection;
        const compositor = connection.compositor orelse return error.WindowCreationFailed;
        const layer_shell = connection.layer_shell orelse return error.LayerShellUnavailable;

        const surface = compositor.createSurface() catch return error.WindowCreationFailed;
        errdefer surface.destroy();

        // Null output: the compositor chooses
        // (wlr-layer-shell-unstable-v1.xml, zwlr_layer_shell_v1.get_layer_surface).
        const layer_surface = layer_shell.getLayerSurface(surface, null, switch (options.layer) {
            .background => .background,
            .bottom => .bottom,
            .top => .top,
            .overlay => .overlay,
        }, options.namespace) catch return error.WindowCreationFailed;
        errdefer layer_surface.destroy();

        // All of this is double-buffered state, applied by the commit in
        // captureInput that asks for the first configure.
        layer_surface.setSize(options.size.width, options.size.height);
        layer_surface.setAnchor(anchorBits(options.anchor));
        layer_surface.setExclusiveZone(exclusiveZone(options.exclusive));
        layer_surface.setMargin(
            options.margin.top,
            options.margin.right,
            options.margin.bottom,
            options.margin.left,
        );
        layer_surface.setKeyboardInteractivity(keyboardInteractivity(layer_surface, options.keyboard));
        switch (options.input) {
            // The initial input region is infinite (wayland.xml,
            // wl_surface.set_input_region), so there is nothing to send.
            .whole => {},
            .none, .rects => sendInputRegion(compositor, surface, options.input) catch
                return error.WindowCreationFailed,
        }

        const scaling: Scaling = .init(connection, surface);

        return .{
            .connection = connection,
            .surface = surface,
            .role = .{ .layer = layer_surface },
            .viewport = scaling.viewport,
            .fractional_scale = scaling.fractional_scale,
            .layer_anchor = options.anchor,
            .preferred = options.size,
            .logical = options.size,
            .pending_logical = options.size,
        };
    }

    pub fn createPopup(
        self: *Platform,
        parent: *Window,
        options: window.PopupOptions,
    ) window.CreatePopupError!Window {
        const connection = self.connection;
        const compositor = connection.compositor orelse return error.WindowCreationFailed;
        const wm_base = connection.wm_base orelse return error.WindowCreationFailed;

        // The compositor copies the rules when get_popup is made, and the
        // positioner can go after it (xdg-shell.xml, xdg_positioner).
        const positioner = positionerFor(wm_base, options) catch return error.WindowCreationFailed;
        defer positioner.destroy();

        const surface = compositor.createSurface() catch return error.WindowCreationFailed;
        errdefer surface.destroy();

        const xdg_surface = wm_base.getXdgSurface(surface) catch return error.WindowCreationFailed;
        errdefer xdg_surface.destroy();

        // A layer surface is not an xdg_surface. Its popup is made without a
        // parent, and the layer shell gives it one before the first commit
        // (wlr-layer-shell-unstable-v1.xml, zwlr_layer_surface_v1.get_popup).
        const xdg_parent: ?*xdg.Surface = switch (parent.role) {
            .toplevel => |role| role.xdg_surface,
            .popup => |role| role.xdg_surface,
            .layer => null,
            // ext-session-lock-v1 gives a lock surface no popups, and a
            // locked compositor shows nothing but lock surfaces
            // (ext_session_lock_v1). What would be a menu is drawn inside it.
            .lock => return error.WindowCreationFailed,
        };
        const popup = xdg_surface.getPopup(xdg_parent, positioner) catch return error.WindowCreationFailed;
        errdefer popup.destroy();
        switch (parent.role) {
            .layer => |layer_surface| layer_surface.getPopup(popup),
            .toplevel, .popup => {},
            // Refused above.
            .lock => unreachable,
        }

        const grabbed = options.grab and grab: {
            const seat = if (connection.seat) |*value| value else {
                std.log.warn("wayland: no seat to grab with; the popup stays until it is closed", .{});
                break :grab false;
            };
            // A grabbing popup on a popup that took no grab is a protocol
            // error (xdg-shell.xml, xdg_popup.grab).
            switch (parent.role) {
                .popup => |role| if (!role.grabbed) {
                    std.log.warn("wayland: the parent popup holds no grab; this one takes none either", .{});
                    break :grab false;
                },
                .toplevel, .layer => {},
                .lock => unreachable,
            }
            // Before the first commit, because a grab on a mapped popup is
            // the invalid_grab protocol error (xdg_popup.error).
            popup.grab(seat.seat, seat.press_serial);
            break :grab true;
        };

        const scaling: Scaling = .init(connection, surface);

        return .{
            .connection = connection,
            .surface = surface,
            .role = .{ .popup = .{
                .xdg_surface = xdg_surface,
                .popup = popup,
                .grabbed = grabbed,
                .options = options,
            } },
            .viewport = scaling.viewport,
            .fractional_scale = scaling.fractional_scale,
            .preferred = options.size,
            .logical = options.size,
            .pending_logical = options.size,
        };
    }

    pub fn outputs(self: *Platform) []const window.Output {
        return self.connection.outputs.items();
    }

    pub fn lockSession(self: *Platform) window.SessionLockError!void {
        return self.connection.session_lock.request();
    }

    pub fn sessionLock(self: *Platform) window.SessionLock {
        return self.connection.session_lock.state;
    }

    pub fn unlockSession(self: *Platform) window.UnlockSessionError!void {
        const connection = self.connection;
        if (!try connection.session_lock.release()) return;
        if (connection.lost) return;
        // The sync the protocol asks of a client that may end right after
        // (ext_session_lock_v1.unlock_and_destroy). A round trip is that
        // sync, waited for, and the events it brings are dispatched as a
        // pump would.
        _ = client.roundtrip(connection.display) catch return connection.fail();
    }

    pub fn createLockSurface(self: *Platform, output: window.OutputId) window.CreateLockSurfaceError!Window {
        const connection = self.connection;
        // Platform.init refuses a connection without wl_compositor.
        const compositor = connection.compositor.?;
        const made = try connection.session_lock.createSurface(compositor, &connection.outputs, output);
        const scaling: Scaling = .init(connection, made.surface);

        // The size is unknown until the configure, which is the only one
        // that counts. Until then the window holds the smallest extent there
        // is, and nothing may be drawn: a buffer before the first configure
        // is a protocol error (ext_session_lock_v1.get_lock_surface).
        const unknown: Extent2D = .{ .width = 1, .height = 1 };
        return .{
            .connection = connection,
            .surface = made.surface,
            .role = .{ .lock = made.slot },
            .viewport = scaling.viewport,
            .fractional_scale = scaling.fractional_scale,
            .preferred = unknown,
            .logical = unknown,
            .pending_logical = unknown,
        };
    }

    pub fn terminationRequested(_: *const Platform) bool {
        return termination.requestedClose();
    }

    pub fn pollEvents(self: *Platform) void {
        var own_slot: [own_slots]WaitSlot = undefined;
        self.pump(.{ .timeout = 0 }, &.{}, &own_slot);
    }

    pub fn waitEvents(self: *Platform) void {
        var own_slot: [own_slots]WaitSlot = undefined;
        self.pump(.blocking, &.{}, &own_slot);
    }

    pub fn waitEventsWith(self: *Platform, seconds: ?f64, sources: []window.WaitSource, slots: []WaitSlot) void {
        self.pump(if (seconds) |requested| timeoutOf(requested) else .blocking, sources, slots);
    }

    pub fn waitEventsTimeout(self: *Platform, seconds: f64) void {
        var own_slot: [own_slots]WaitSlot = undefined;
        self.pump(timeoutOf(seconds), &.{}, &own_slot);
    }

    const Pump = union(enum) { blocking, timeout: u64 };

    fn timeoutOf(seconds: f64) Pump {
        // A non-positive or non-finite request is a drain, not a wait. NaN
        // compares false against everything and lands here too.
        if (!(seconds > 0)) return .{ .timeout = 0 };

        const requested = seconds * std.time.ns_per_s;
        const ceiling: f64 = @floatFromInt(std.time.ns_per_hour);
        return .{ .timeout = @intFromFloat(@min(requested, ceiling)) };
    }

    // One wait and one dispatch. It returns when the compositor has sent
    // something, when one of `sources` is ready, or when the time is up,
    // whichever is first.
    fn pump(self: *Platform, mode: Pump, all_sources: []window.WaitSource, slots: []WaitSlot) void {
        for (all_sources) |*source| source.ready = .{};
        // Too few slots is the caller's defect: a debug build stops at it, and
        // otherwise the wait takes the sources that have a slot and leaves the
        // rest unwatched for this turn.
        std.debug.assert(slots.len >= window.waitSlots(all_sources.len));
        if (slots.len < own_slots) return;
        const sources = all_sources[0..@min(all_sources.len, slots.len - own_slots)];

        const connection = self.connection;
        if (connection.lost) return;
        const display = connection.display;

        // What is already queued is delivered before any sleep, and having
        // delivered it is a reason not to sleep at all: the caller has events
        // to look at.
        var delivered: u32 = 0;
        while (!client.prepareRead(display)) {
            delivered += client.dispatchPending(display) catch return connection.fail();
        }

        // Requests are buffered until something sends them, and a wait on an
        // unsent commit would be waiting for an answer to a question the
        // compositor has not been asked.
        client.flush(display) catch |err| switch (err) {
            // The compositor has not drained the socket. The requests stay
            // queued and the next flush sends them.
            error.WouldBlock => {},
            error.ConnectionLost => {
                client.cancelRead(display);
                return connection.fail();
            },
        };

        // A key repeat is the one thing here that comes from the clock rather
        // than from the socket, so a wait that ignored it would swallow the
        // repeat for as long as the wait lasted.
        var wait: ?u64 = switch (mode) {
            .blocking => null,
            .timeout => |ns| ns,
        };
        if (connection.seat) |*seat| {
            if (seat.repeatWait()) |remaining| {
                wait = if (wait) |requested| @min(requested, remaining) else remaining;
            }
        }

        if (delivered != 0) wait = 0;

        const fds = slots[0..window.waitSlots(sources.len)];
        fds[0] = .{ .fd = client.descriptor(display), .events = linux.POLL.IN };
        for (sources, fds[1..][0..sources.len]) |source, *slot| {
            var events: i16 = 0;
            if (source.read) events |= linux.POLL.IN;
            if (source.write) events |= linux.POLL.OUT;
            slot.* = .{ .fd = source.fd, .events = events };
        }
        // Last, after the sources, so their slots keep the indices they had.
        const signal_slot = &fds[fds.len - 1];
        signal_slot.* = .{ .fd = termination.descriptor(), .events = linux.POLL.IN };
        for (fds) |*slot| slot.revents = 0;

        var limit: linux.timespec = undefined;
        if (wait) |ns| limit = .{
            .sec = @intCast(ns / std.time.ns_per_s),
            .nsec = @intCast(ns % std.time.ns_per_s),
        };
        // An interrupted or failed wait reports nothing ready, and the caller
        // comes round again as it would after a timeout.
        const woken = linux.errno(linux.ppoll(fds.ptr, fds.len, if (wait != null) &limit else null, null)) == .SUCCESS;

        // The announcement made above is settled one way or the other. An
        // error on the socket goes to the read too, which is what reports it.
        if (woken and fds[0].revents != 0) {
            client.readEvents(display) catch return connection.fail();
        } else {
            client.cancelRead(display);
        }
        _ = client.dispatchPending(display) catch return connection.fail();

        if (woken and signal_slot.revents != 0) _ = termination.take();
        if (woken) {
            for (sources, fds[1..][0..sources.len]) |*source, slot| {
                source.ready = .{
                    .read = slot.revents & linux.POLL.IN != 0,
                    .write = slot.revents & linux.POLL.OUT != 0,
                    .closed = slot.revents & (linux.POLL.HUP | linux.POLL.ERR | linux.POLL.NVAL) != 0,
                };
            }
        }

        if (connection.seat) |*seat| seat.deliverRepeats();
    }
};

// Makes `region` the surface's pending input region.
fn sendInputRegion(
    compositor: *wl.Compositor,
    surface: *wl.Surface,
    region: window.InputRegion,
) window.InputRegionError!void {
    const rects: []const window.LogicalRect = switch (region) {
        // A null region is an infinite one (wayland.xml,
        // wl_surface.set_input_region).
        .whole => return surface.setInputRegion(null),
        .none => &.{},
        .rects => |rects| rects,
    };
    const built = compositor.createRegion() catch return error.InputRegionFailed;
    // The request copies the region, so it can go at once (the same
    // request's description).
    defer built.destroy();
    for (rects) |rect| built.add(rect.x, rect.y, rect.width, rect.height);
    surface.setInputRegion(built);
}

fn decorate(connection: *Connection, toplevel: *xdg.Toplevel) ?*zxdg.ToplevelDecorationV1 {
    const manager = connection.decorations orelse {
        // Without the protocol the compositor expects the client to draw its
        // own frame. Nothing here draws one, so the window appears undecorated.
        return null;
    };
    const decoration = manager.getToplevelDecoration(toplevel) catch |err| {
        std.log.warn("wayland: cannot request a server-side decoration: {t}", .{err});
        return null;
    };
    decoration.setMode(.server_side);
    return decoration;
}

// The anchor is a bitfield that the bindings carry as an enum of its four
// named bits, so a combination is made from the integer.
fn anchorBits(edges: window.Edges) zwlr.ZwlrLayerSurfaceV1.Anchor {
    const Anchor = zwlr.ZwlrLayerSurfaceV1.Anchor;
    var bits: u32 = 0;
    if (edges.top) bits |= @backingInt(Anchor.top);
    if (edges.bottom) bits |= @backingInt(Anchor.bottom);
    if (edges.left) bits |= @backingInt(Anchor.left);
    if (edges.right) bits |= @backingInt(Anchor.right);
    return @fromBackingInt(bits);
}

fn exclusiveZone(zone: window.ExclusiveZone) i32 {
    return switch (zone) {
        .yield => 0,
        .reserve => |distance| distance,
        .ignore => -1,
    };
}

// A positioner holding the rules of `options`.
fn positionerFor(wm_base: *xdg.WmBase, options: window.PopupOptions) !*xdg.Positioner {
    const positioner = try wm_base.createPositioner();
    const largest = std.math.maxInt(i32);
    positioner.setSize(@intCast(@min(options.size.width, largest)), @intCast(@min(options.size.height, largest)));
    positioner.setAnchorRect(options.rect.x, options.rect.y, options.rect.width, options.rect.height);
    positioner.setAnchor(positionerPlacement(xdg.Positioner.Anchor, options.anchor));
    positioner.setGravity(positionerPlacement(xdg.Positioner.Gravity, options.gravity));
    positioner.setConstraintAdjustment(adjustmentBits(options.adjustment));
    positioner.setOffset(options.offset[0], options.offset[1]);
    return positioner;
}

// The positioner's anchor and gravity are two enums with the same members,
// and both call the centre `none` (xdg-shell.xml, xdg_positioner).
fn positionerPlacement(comptime T: type, placement: window.Placement) T {
    return switch (placement) {
        .centre => .none,
        inline else => |named| @field(T, @tagName(named)),
    };
}

// A bitfield carried as an enum of its named bits, like the anchor above.
fn adjustmentBits(adjustment: window.PopupAdjustment) xdg.Positioner.ConstraintAdjustment {
    const Bits = xdg.Positioner.ConstraintAdjustment;
    var bits: u32 = 0;
    if (adjustment.slide_x) bits |= @backingInt(Bits.slide_x);
    if (adjustment.slide_y) bits |= @backingInt(Bits.slide_y);
    if (adjustment.flip_x) bits |= @backingInt(Bits.flip_x);
    if (adjustment.flip_y) bits |= @backingInt(Bits.flip_y);
    if (adjustment.resize_x) bits |= @backingInt(Bits.resize_x);
    if (adjustment.resize_y) bits |= @backingInt(Bits.resize_y);
    return @fromBackingInt(bits);
}

// `on_demand` entered the protocol at version 4
// (zwlr_layer_surface_v1.keyboard_interactivity), and a value the compositor
// does not know is the invalid_keyboard_interactivity protocol error. Against
// an older compositor the surface goes without the keyboard: `exclusive` would
// take it from every window, which nobody who asked for `on_demand` wanted.
const on_demand_since = 4;

fn keyboardInteractivity(
    layer_surface: *zwlr.ZwlrLayerSurfaceV1,
    requested: window.KeyboardFocus,
) zwlr.ZwlrLayerSurfaceV1.KeyboardInteractivity {
    return switch (requested) {
        .none => .none,
        .exclusive => .exclusive,
        .on_demand => {
            const version = layer_surface.proxy().version();
            if (version >= on_demand_since) return .on_demand;
            std.log.warn(
                "wayland: layer shell version {d} has no on-demand keyboard focus; the surface takes none",
                .{version},
            );
            return .none;
        },
    };
}

// The pair that carries a fractional scale for one surface.
const Scaling = struct {
    viewport: ?*wp_viewporter.Viewport,
    fractional_scale: ?*wp_fractional_scale.FractionalScaleV1,

    // Created together or not at all, which Platform.init already guaranteed
    // for the two managers. A surface that gets neither falls back to the
    // integer buffer scale.
    fn init(connection: *Connection, surface: *wl.Surface) Scaling {
        const manager = connection.fractional_scales orelse return .none;
        const viewporter = connection.viewporter orelse return .none;

        const fractional_scale = manager.getFractionalScale(surface) catch return .none;
        const viewport = viewporter.getViewport(surface) catch {
            fractional_scale.destroy();
            return .none;
        };
        return .{ .viewport = viewport, .fractional_scale = fractional_scale };
    }

    const none: Scaling = .{ .viewport = null, .fractional_scale = null };
};

// What the compositor takes the surface to be. The role owns the configure
// sequence: who sends it, what it carries and which object acknowledges it.
const Role = union(enum) {
    toplevel: struct {
        xdg_surface: *xdg.Surface,
        toplevel: *xdg.Toplevel,
        decoration: ?*zxdg.ToplevelDecorationV1,
    },
    layer: *zwlr.ZwlrLayerSurfaceV1,
    popup: struct {
        xdg_surface: *xdg.Surface,
        popup: *xdg.Popup,
        // Whether it asked for an explicit grab, which a popup opened on it
        // needs before it may ask for one.
        grabbed: bool,
        // The rules it was placed by, which a new size is placed by again.
        options: window.PopupOptions,
        // The token of the last reposition asked for.
        repositions: u32 = 0,
        // Where the compositor puts it, relative to its parent's window
        // geometry: as the sequence under way says, and as the last one
        // applied said (xdg-shell.xml, xdg_popup.configure).
        pending_place: [2]i32 = .{ 0, 0 },
        place: ?[2]i32 = null,
    },
    lock: *session_lock.Surface,
};

pub const Window = struct {
    connection: *Connection,

    surface: *wl.Surface,
    role: Role,
    viewport: ?*wp_viewporter.Viewport,
    fractional_scale: ?*wp_fractional_scale.FractionalScaleV1,

    // Null until captureInput and again after releaseInput. Routing is switched
    // here rather than by detaching, because libwayland takes a proxy's
    // dispatcher once and there is no request to take it back.
    input: ?*Input = null,
    listening: bool = false,

    // Next window in the connection's list. Linked by captureInput, which is
    // also where this window's address stops moving.
    next: ?*Window = null,

    // The edges a layer surface was anchored to, which decide the sizes it
    // may ask for later. Unused by the other roles.
    layer_anchor: window.Edges = .{},

    // What the caller asked for. A configure is free to leave the size to the
    // client, and this is the answer given when it does.
    preferred: Extent2D,

    // The proportions a toplevel keeps while it floats, the size the last
    // configure proposed before they were applied, and whether that configure
    // left the window floating. The proposal is kept so that a change of
    // proportions is fitted to what the compositor offered, not to a size an
    // earlier ratio already shrank. Unused by the other roles.
    aspect: ?window.Aspect = null,
    proposed: Extent2D = .{ .width = 0, .height = 0 },
    floating: bool = true,

    // The size the compositor recommends a toplevel stay within, such as its
    // output less the panels, from the last configure_bounds. Null while it
    // has said none. Unused by the other roles.
    suggested_bounds: ?Extent2D = null,

    // A toplevel's configure sequence is a set of events that the
    // xdg_surface.configure closes, and the whole set is meant to be applied at
    // once (xdg-shell.xml, xdg_surface.configure). These accumulate it; the
    // fields below hold what was applied. A layer surface's configure is one
    // event and passes through the same pair.
    pending_logical: Extent2D,
    pending_scale: u32 = scale_denominator,

    logical: Extent2D,
    scale: u32 = scale_denominator,

    configured: bool = false,
    closed: bool = false,

    // The buffer showPixels last committed, until the compositor releases it
    // or another replaces it. smithay 0.7 reads a wl_shm buffer when it first
    // draws the surface rather than when it is committed
    // (src/backend/renderer/utils/wayland.rs, RendererSurfaceState::update_buffer
    // keeps the buffer and clears the textures), so one destroyed sooner would
    // leave nothing to read on a surface not yet drawn.
    shown: ?*wl.Buffer = null,

    // The frame callback requestFrame made, until its done arrives.
    frame_callback: ?*wl.Callback = null,

    pub fn deinit(self: *Window) void {
        self.connection.unregister(self);
        self.input = null;
        if (self.shown) |buffer| buffer.destroy();
        // wl_callback has no destructor request (wayland.xml), so an
        // unanswered one is dropped on this side only.
        if (self.frame_callback) |callback| callback.proxy().destroy();
        if (self.fractional_scale) |scale| scale.destroy();
        if (self.viewport) |viewport| viewport.destroy();
        switch (self.role) {
            .toplevel => |role| {
                if (role.decoration) |decoration| decoration.destroy();
                role.toplevel.destroy();
                role.xdg_surface.destroy();
            },
            .layer => |layer_surface| layer_surface.destroy(),
            .popup => |role| {
                role.popup.destroy();
                role.xdg_surface.destroy();
            },
            .lock => |slot| slot.destroy(),
        }
        self.surface.destroy();
        self.* = undefined;
    }

    pub fn shouldClose(self: *Window) bool {
        return self.closed or self.connection.lost or termination.requestedClose();
    }

    pub fn nativeHandles(self: *Window) window.NativeHandles {
        return .{ .wayland = .{
            .display = @ptrCast(self.connection.display),
            .surface = @ptrCast(self.surface),
        } };
    }

    pub fn captureInput(self: *Window, input: *Input) void {
        self.input = input;

        self.connection.register(self);

        if (!self.listening) {
            self.surface.setListener(*Window, onSurface, self);
            switch (self.role) {
                .toplevel => |role| {
                    role.xdg_surface.setListener(*Window, onXdgSurface, self);
                    role.toplevel.setListener(*Window, onToplevel, self);
                },
                .layer => |layer_surface| layer_surface.setListener(*Window, onLayerSurface, self),
                .popup => |role| {
                    role.xdg_surface.setListener(*Window, onXdgSurface, self);
                    role.popup.setListener(*Window, onPopup, self);
                },
                // Its listener was set when it was made, and holds what
                // arrived since.
                .lock => |slot| slot.window = self,
            }
            if (self.fractional_scale) |scale| scale.setListener(*Window, onFractionalScale, self);
            self.listening = true;

            switch (self.role) {
                // A surface with a role is configured in answer to a commit,
                // and this is the only commit this backend sends: everything
                // after it rides on the commit that presents a frame, so that
                // a new size and the buffer drawn for it are applied together.
                .toplevel, .layer, .popup => self.surface.commit(),
                // A lock surface is configured without one, and a commit
                // before its first ack_configure is a protocol error
                // (ext_session_lock_surface_v1).
                .lock => |slot| if (slot.early) |early| {
                    slot.early = null;
                    self.configureLock(early);
                },
            }
            self.awaitConfigure();
        }

        self.submitMetrics();
    }

    pub fn releaseInput(self: *Window) void {
        self.input = null;
    }

    pub fn setCursorMode(self: *Window, mode: window.CursorMode) window.CursorModeError!void {
        const seat = if (self.connection.seat) |*value| value else return error.CursorModeUnavailable;
        return seat.setCursorMode(self, mode);
    }

    // Null output: the compositor picks one, which in practice is the one the
    // window is on (xdg-shell.xml, xdg_toplevel.set_fullscreen). The answer is
    // a configure with the output's size, which reaches the caller as
    // SurfaceMetrics through the ordinary path; leaving fullscreen is answered
    // the same way, and a zero size there falls back to the preferred one.
    pub fn setFullscreen(self: *Window, fullscreen: bool) void {
        switch (self.role) {
            .toplevel => |role| if (fullscreen) role.toplevel.setFullscreen(null) else role.toplevel.unsetFullscreen(),
            // A layer surface's extent is its anchors and its size, a
            // popup's is its positioner's, and a lock surface's is its
            // output's. None of the protocols has a request that overrides
            // them.
            .layer, .popup, .lock => {},
        }
    }

    pub fn setKeyboardFocus(self: *Window, focus: window.KeyboardFocus) void {
        switch (self.role) {
            .layer => |layer_surface| {
                layer_surface.setKeyboardInteractivity(keyboardInteractivity(layer_surface, focus));
                // Before captureInput the surface has not had its first
                // commit, and the state goes with that one.
                if (self.listening) self.surface.commit();
            },
            .toplevel, .popup, .lock => {},
        }
    }

    pub fn setLayerSize(self: *Window, size: Extent2D, exclusive: window.ExclusiveZone) error{InvalidLayerSize}!void {
        switch (self.role) {
            .layer => |layer_surface| {
                try window.validateLayerSize(size, self.layer_anchor);
                // A configure that leaves an axis to the client is answered
                // with this from now on.
                self.preferred = size;
                layer_surface.setSize(size.width, size.height);
                layer_surface.setExclusiveZone(exclusiveZone(exclusive));
                if (self.listening) self.surface.commit();
            },
            .toplevel, .popup, .lock => {},
        }
    }

    pub fn setLayerMargin(self: *Window, margin: window.Margins) void {
        switch (self.role) {
            .layer => |layer_surface| {
                layer_surface.setMargin(margin.top, margin.right, margin.bottom, margin.left);
                if (self.listening) self.surface.commit();
            },
            .toplevel, .popup, .lock => {},
        }
    }

    pub fn popupPlace(self: *const Window) ?[2]i32 {
        return switch (self.role) {
            .popup => |role| role.place,
            .toplevel, .layer, .lock => null,
        };
    }

    pub fn resizePopup(self: *Window, size: Extent2D) window.ResizePopupError!void {
        const role = switch (self.role) {
            .popup => |*role| role,
            .toplevel, .layer, .lock => return,
        };
        var options = role.options;
        options.size = size;
        try options.validate();
        // "since 3" (xdg-shell.xml, xdg_popup.reposition). The popup's
        // version is the xdg_wm_base's it was made from.
        if (role.popup.proxy().version() < 3) return error.Unsupported;
        // createPopup could not have made the popup without it, and nothing
        // unbinds it before Platform.deinit.
        const wm_base = self.connection.wm_base.?;
        const positioner = positionerFor(wm_base, options) catch return error.ResizeFailed;
        defer positioner.destroy();
        role.repositions +%= 1;
        // Answered by repositioned, then xdg_popup.configure with the size,
        // then xdg_surface.configure (xdg-shell.xml, xdg_popup.reposition),
        // which onPopup and the surface's configure take as they take the
        // first. A configure that leaves the size out falls back to this.
        role.popup.reposition(positioner, role.repositions);
        role.options = options;
        self.preferred = size;
    }

    pub fn setAspect(self: *Window, aspect: ?window.Aspect) void {
        switch (self.role) {
            .toplevel => {
                self.aspect = aspect;
                if (!self.floating) return;
                self.pending_logical = self.keptSize(self.proposed);
                // Before the first configure the size goes with the answer
                // to it. After it, a floating window's size is the client's
                // to choose, and the metrics carry the choice to the frame
                // that commits it.
                if (self.configured) self.applyPending(null);
            },
            .layer, .popup, .lock => {},
        }
    }

    // `size` as the window takes it: fitted to its proportions while it
    // floats, as it is otherwise.
    fn keptSize(self: *const Window, size: Extent2D) Extent2D {
        const aspect = self.aspect orelse return size;
        return if (self.floating) window.fitAspect(size, aspect) else size;
    }

    pub fn bounds(self: *const Window) ?Extent2D {
        return switch (self.role) {
            .toplevel => self.suggested_bounds,
            .layer, .popup, .lock => null,
        };
    }

    pub fn setSize(self: *Window, size: Extent2D) void {
        switch (self.role) {
            .toplevel => {
                // The answer to a configure that leaves the size to the
                // client, which the first one often does.
                self.preferred = size;
                if (!self.floating) return;
                self.pending_logical = self.keptSize(size);
                if (self.configured) self.applyPending(null);
            },
            .layer, .popup, .lock => {},
        }
    }

    pub fn setMinSize(self: *Window, size: ?Extent2D) void {
        switch (self.role) {
            .toplevel => |role| sendMinSize(role.toplevel, size),
            .layer, .popup, .lock => {},
        }
    }

    // `size` as the window takes it when the compositor asked for it outside
    // a drag, while it floats: the side the compositor moved from the size the
    // window has decides and the other follows (`window.fitRequest`).
    fn requestedSize(self: *const Window, size: Extent2D) Extent2D {
        const aspect = self.aspect orelse return size;
        return window.fitRequest(self.logical, size, aspect);
    }

    pub fn setInputRegion(self: *Window, region: window.InputRegion) window.InputRegionError!void {
        // Platform.init refuses a connection without wl_compositor, and
        // nothing unbinds it before Platform.deinit, which every window
        // precedes.
        const compositor = self.connection.compositor.?;
        return sendInputRegion(compositor, self.surface, region);
    }

    // Reached only through window.Window.showPixels, whose validatePixels
    // holds the byte count at or below maxInt(i32): every cast to i32 below
    // fits by that.
    pub fn showPixels(self: *Window, extent: Extent2D, pixels: []const u32) window.ShowPixelsError!void {
        if (!self.configured) return error.Unconfigured;
        const current = self.framebufferExtent();
        if (extent.width != current.width or extent.height != current.height) return error.StaleExtent;

        // xrgb8888 is one of the two formats every compositor takes
        // (wayland.xml, wl_shm.format).
        // The buffer is the configured size in pixels, so the viewport set
        // when the configure was applied, or the integer buffer scale, maps
        // it onto the logical rectangle unchanged.
        try self.attachShared(extent, pixels, .xrgb8888);
    }

    pub fn showClear(self: *Window) window.ShowClearError!void {
        if (!self.configured) return error.Unconfigured;
        // The viewport set when the configure was applied stretches the one
        // pixel over the logical rectangle (viewporter.xml, wp_viewport: with
        // no source rectangle the whole buffer is the source, scaled to the
        // destination size). Without a viewport the surface would take the
        // buffer's size.
        if (self.viewport == null) return error.NoViewport;
        // argb8888 is the other format every compositor takes (wayland.xml,
        // wl_shm.format), and a zero alpha shows nothing.
        const clear = [_]u32{0};
        self.attachShared(.{ .width = 1, .height = 1 }, &clear, .argb8888) catch |err| switch (err) {
            error.SharedMemoryFailed => return error.SharedMemoryFailed,
        };
    }

    // `pixels`, `extent` large, in memory shared with the compositor,
    // attached and committed in place of what the surface showed.
    fn attachShared(self: *Window, extent: Extent2D, pixels: []const u32, format: wl.Shm.Format) error{SharedMemoryFailed}!void {
        const shm = self.connection.shm orelse return error.SharedMemoryFailed;
        const size = pixels.len * @sizeOf(u32);
        const fd = try sharedMemory(pixels, size);
        // libwayland duplicates a descriptor as the request is marshalled
        // (wayland 1.26.0, src/connection.c:849, wl_closure_marshal), so this
        // one can go as soon as the pool is asked for.
        defer _ = std.c.close(fd);
        const pool = shm.createPool(fd, @intCast(size)) catch return error.SharedMemoryFailed;
        // The memory stays for as long as a buffer made from it does
        // (wayland.xml, wl_shm_pool.destroy).
        defer pool.destroy();
        const buffer = pool.createBuffer(
            0,
            @intCast(extent.width),
            @intCast(extent.height),
            @intCast(extent.width * @sizeOf(u32)),
            format,
        ) catch return error.SharedMemoryFailed;
        buffer.setListener(*Window, onBuffer, self);

        self.surface.attach(buffer, 0, 0);
        const whole = std.math.maxInt(i32);
        if (self.surface.proxy().version() >= wl.Surface.since.damageBuffer)
            self.surface.damageBuffer(0, 0, whole, whole)
        else
            self.surface.damage(0, 0, whole, whole);
        self.surface.commit();

        // Its memory is never written again, which is what allows it to go
        // before its release (wayland.xml, wl_surface.attach), and the
        // compositor reads the one just committed from now on.
        if (self.shown) |previous| previous.destroy();
        self.shown = buffer;
    }

    pub fn requestFrame(self: *Window) window.RequestFrameError!void {
        // The listener holds this address, which stops moving at
        // captureInput.
        if (!self.listening) return error.NotCaptured;
        if (self.frame_callback != null) return;
        const callback = self.surface.frame() catch return error.FrameRequestFailed;
        callback.setListener(*Window, onFrame, self);
        self.frame_callback = callback;
    }

    pub fn framePending(self: *const Window) bool {
        return self.frame_callback != null;
    }

    pub fn clipboardText(self: *Window, buffer: []u8) window.ClipboardError![]const u8 {
        const seat = if (self.connection.seat) |*value| value else return error.ClipboardUnavailable;
        return seat.clipboardText(buffer);
    }

    pub fn setClipboardText(self: *Window, text: [:0]const u8) void {
        const seat = if (self.connection.seat) |*value| value else return;
        seat.setClipboardText(text);
    }

    // The buffer the caller should render into. Rounded to the nearest pixel
    // and never zero: a swapchain cannot be made for an empty extent, and a
    // compositor is free to configure a size that scales down to nothing.
    fn framebufferExtent(self: *const Window) Extent2D {
        return .{
            .width = scalePixels(self.logical.width, self.scale),
            .height = scalePixels(self.logical.height, self.scale),
        };
    }

    fn submitMetrics(self: *Window) void {
        const input = self.input orelse return;
        const scale: f32 = @as(f32, @floatFromInt(self.scale)) / scale_denominator;
        input.submit(.{ .surface_metrics = .{
            .logical_size = .{
                @floatFromInt(self.logical.width),
                @floatFromInt(self.logical.height),
            },
            .framebuffer_extent = self.framebufferExtent(),
            .scale = .{ scale, scale },
            .generation = input.nextMetricsGeneration(),
        } });
    }

    fn awaitConfigure(self: *Window) void {
        var attempts: u32 = 0;
        while (!self.configured and !self.connection.lost and attempts < configure_round_trips) {
            attempts += 1;
            _ = client.roundtrip(self.connection.display) catch return self.connection.fail();
        }
        if (!self.configured and !self.connection.lost) {
            std.log.warn(
                "wayland: no configure after {d} round trips; using the requested {d}x{d}",
                .{ configure_round_trips, self.preferred.width, self.preferred.height },
            );
        }
    }

    // Latches what the configure sequence accumulated.
    //
    // `serial` is the configure that closed the sequence, and is absent when a
    // scale arrived on its own. Nothing in the protocols promises
    // a configure after a scale change, so waiting for one would leave the
    // buffer at the old scale for as long as the window kept its size.
    fn applyPending(self: *Window, serial: ?u32) void {
        const changed = self.logical.width != self.pending_logical.width or
            self.logical.height != self.pending_logical.height or
            self.scale != self.pending_scale;

        self.logical = self.pending_logical;
        self.scale = self.pending_scale;

        // The viewport is what makes a fractional scale exact: the buffer is
        // whole pixels, and this maps it onto the logical rectangle the
        // compositor asked for. Double-buffered like the buffer it describes,
        // so it takes effect with the commit that presents the next frame.
        if (self.viewport) |viewport| viewport.setDestination(
            @intCast(self.logical.width),
            @intCast(self.logical.height),
        );

        if (serial) |configure| {
            switch (self.role) {
                .toplevel => |role| role.xdg_surface.ackConfigure(configure),
                .layer => |layer_surface| layer_surface.ackConfigure(configure),
                .popup => |*role| {
                    role.xdg_surface.ackConfigure(configure);
                    role.place = role.pending_place;
                },
                .lock => |slot| slot.ack(configure),
            }
            self.configured = true;
            // A new size reaches the compositor with the frame the metrics
            // below ask for. An unchanged one asks for no frame, so nothing
            // would commit. The protocols allow that: a commit need not follow
            // an acknowledgement at once (wlr-layer-shell-unstable-v1.xml,
            // ack_configure). But niri 26.04 holds its next configure until a
            // commit or a timeout, and an interactive resize that a kept
            // aspect answered with the same size stalled at every step
            // (measured). A commit with no new buffer keeps the picture and
            // carries the acknowledgement.
            //
            // Not on a lock surface. Its configures follow its output rather
            // than a resize, and a commit before its first buffer is the
            // null_buffer protocol error where a compositor reads "committed
            // with a null buffer" to include no buffer yet
            // (ext_session_lock_surface_v1.error); whether one was presented
            // is the graphics device's business and unknown here.
            if (!changed and self.role != .lock) self.surface.commit();
        }
        if (changed) self.submitMetrics();
    }

    // A lock surface's configure: an exact size (ext_session_lock_surface_v1
    // .configure). A zero there is outside the protocol's meaning and is
    // held in range like any other.
    pub fn configureLock(self: *Window, configure: session_lock.Configure) void {
        self.pending_logical = viewportExtent(configure.width, configure.height);
        self.applyPending(configure.serial);
    }
};

// A size from a configure, held to what the viewport takes as a destination:
// signed and not zero (viewporter.xml, wp_viewport.set_destination). Both
// ends come from outside, from the compositor or from a fallback to the
// caller's preferred size.
fn viewportExtent(width: u32, height: u32) Extent2D {
    const largest = std.math.maxInt(i32);
    return .{
        .width = std.math.clamp(width, 1, largest),
        .height = std.math.clamp(height, 1, largest),
    };
}

fn scalePixels(logical: u32, scale: u32) u32 {
    const scaled = (@as(u64, logical) * scale + scale_denominator / 2) / scale_denominator;
    return @intCast(@max(1, @min(scaled, std.math.maxInt(u32))));
}

// A memory file of `size` bytes holding `pixels` in the byte order wl_shm's
// formats are defined in, which is little endian (wayland.xml, wl_shm.format).
// The mapping goes before this returns: the compositor maps the file itself,
// and this process holds nothing of the picture but the descriptor.
fn sharedMemory(pixels: []const u32, size: usize) error{SharedMemoryFailed}!i32 {
    const created = linux.memfd_create("lenore-pixels", linux.MFD.CLOEXEC);
    if (linux.errno(created) != .SUCCESS) return error.SharedMemoryFailed;
    const fd: i32 = @intCast(created);
    errdefer _ = std.c.close(fd);

    if (linux.errno(linux.ftruncate(fd, @intCast(size))) != .SUCCESS) return error.SharedMemoryFailed;
    const mapping = std.posix.mmap(null, size, .{ .READ = true, .WRITE = true }, .{ .TYPE = .SHARED }, fd, 0) catch
        return error.SharedMemoryFailed;
    defer std.posix.munmap(mapping);

    const target = std.mem.bytesAsSlice(u32, mapping);
    switch (comptime builtin.cpu.arch.endian()) {
        .little => @memcpy(target, pixels),
        .big => for (target, pixels) |*slot, pixel| {
            slot.* = @byteSwap(pixel);
        },
    }
    return fd;
}

fn onBuffer(buffer: *wl.Buffer, event: wl.Buffer.Event, self: *Window) void {
    switch (event) {
        // The surface keeps what it shows (wayland.xml, wl_surface.attach).
        // A buffer replaced before its release was destroyed then, and
        // libwayland delivers nothing to a destroyed proxy.
        .release => if (self.shown == buffer) {
            buffer.destroy();
            self.shown = null;
        },
    }
}

fn onFrame(callback: *wl.Callback, event: wl.Callback.Event, self: *Window) void {
    switch (event) {
        // The compositor destroys the object once it has fired (wayland.xml,
        // wl_surface.frame), and the proxy goes with it. The time it carries
        // has an undefined base and is not used.
        .done => {
            callback.proxy().destroy();
            self.frame_callback = null;
        },
    }
}

fn onXdgSurface(_: *xdg.Surface, event: xdg.Surface.Event, self: *Window) void {
    switch (event) {
        .configure => |configure| self.applyPending(configure.serial),
    }
}

fn onToplevel(_: *xdg.Toplevel, event: xdg.Toplevel.Event, self: *Window) void {
    switch (event) {
        .configure => |configure| {
            // Zero means the compositor has no opinion and the client picks
            // (xdg-shell.xml, xdg_toplevel.configure). A negative width is not
            // in the protocol, and is read the same way rather than cast.
            self.proposed = .{
                .width = if (configure.width > 0) @intCast(configure.width) else self.preferred.width,
                .height = if (configure.height > 0) @intCast(configure.height) else self.preferred.height,
            };
            const states = configure.states.u32Slice();
            self.floating = floats(states);
            // A size the compositor left to the client has no side it moved,
            // and a drag's size is a maximum, so neither may grow a side past
            // the proposal (`window.fitRequest`).
            const explicit = configure.width > 0 and configure.height > 0;
            self.pending_logical = if (explicit and self.floating and !resizing(states))
                self.requestedSize(self.proposed)
            else
                self.keptSize(self.proposed);
        },
        .close => self.closed = true,
        // Zero in both means unknown, as if none had been sent
        // (xdg-shell.xml, xdg_toplevel.configure_bounds). It comes before the
        // configure it belongs to and only informs the client's own choice.
        .configure_bounds => |bounds| self.suggested_bounds = if (bounds.width > 0 and bounds.height > 0)
            .{ .width = @intCast(bounds.width), .height = @intCast(bounds.height) }
        else
            null,
        // The set of state changes the compositor supports, which nothing here
        // acts on: nothing asks to be maximized or fullscreen.
        .wm_capabilities => {},
    }
}

// Whether a window in these states may take a size other than the one
// proposed. See `window.Aspect` for why these two may not and the tiled
// states may.
fn floats(states: []const u32) bool {
    for (states) |state| switch (@as(xdg.Toplevel.State, @fromBackingInt(state))) {
        .maximized, .fullscreen => return false,
        else => {},
    };
    return true;
}

// Zero in both is "no minimum" (xdg-shell.xml, xdg_toplevel.set_min_size). A
// side past what the request carries is held at it.
fn sendMinSize(toplevel: *xdg.Toplevel, size: ?Extent2D) void {
    const wanted = size orelse return toplevel.setMinSize(0, 0);
    toplevel.setMinSize(
        std.math.cast(i32, wanted.width) orelse std.math.maxInt(i32),
        std.math.cast(i32, wanted.height) orelse std.math.maxInt(i32),
    );
}

// Whether the window is being dragged to a size, in which case the proposed
// one is a maximum (xdg-shell.xml, xdg_toplevel.state, resizing).
fn resizing(states: []const u32) bool {
    for (states) |state| {
        if (@as(xdg.Toplevel.State, @fromBackingInt(state)) == .resizing) return true;
    }
    return false;
}

fn onLayerSurface(
    _: *zwlr.ZwlrLayerSurfaceV1,
    event: zwlr.ZwlrLayerSurfaceV1.Event,
    self: *Window,
) void {
    switch (event) {
        .configure => |configure| {
            // Zero leaves the dimension to the client
            // (zwlr_layer_surface_v1.configure), which already said what it
            // wanted when it set its size.
            //
            // A compositor may answer zero on the very axis the client left
            // to it, so the fallback is held in range too.
            const width = if (configure.width > 0) configure.width else self.preferred.width;
            const height = if (configure.height > 0) configure.height else self.preferred.height;
            self.pending_logical = viewportExtent(width, height);
            self.applyPending(configure.serial);
        },
        // The output went away or the user dismissed the surface, and the
        // compositor ignores it from here on (zwlr_layer_surface_v1.closed).
        .closed => self.closed = true,
    }
}

fn onPopup(_: *xdg.Popup, event: xdg.Popup.Event, self: *Window) void {
    switch (event) {
        .configure => |configure| {
            // Applied with the xdg_surface.configure that closes the sequence,
            // as a toplevel's is. The position is where the compositor put
            // the popup, relative to its parent (xdg-shell.xml,
            // xdg_popup.configure), which popupPlace reads. The size is the window
            // geometry's, which is the whole surface because nothing here
            // sets one. A non-positive size is not in the protocol and falls
            // back to the one asked for.
            const width: u32 = if (configure.width > 0) @intCast(configure.width) else self.preferred.width;
            const height: u32 = if (configure.height > 0) @intCast(configure.height) else self.preferred.height;
            self.pending_logical = viewportExtent(width, height);
            switch (self.role) {
                .popup => |*role| role.pending_place = .{ configure.x, configure.y },
                .toplevel, .layer, .lock => {},
            }
        },
        // Dismissed by the compositor and already unmapped, and the client is
        // to destroy it (xdg_popup.popup_done).
        .popup_done => self.closed = true,
        // In answer to xdg_popup.reposition, ahead of the configure that
        // carries the size; the token is not needed, since the last size
        // asked for is the one kept and the configure says what was given.
        .repositioned => {},
    }
}

fn onFractionalScale(
    _: *wp_fractional_scale.FractionalScaleV1,
    event: wp_fractional_scale.FractionalScaleV1.Event,
    self: *Window,
) void {
    switch (event) {
        .preferred_scale => |preferred| {
            if (preferred.scale == 0) {
                std.log.warn("wayland: the compositor sent a zero fractional scale; ignored", .{});
                return;
            }
            self.pending_scale = preferred.scale;

            // Before the first configure there is one on the way to latch this
            // with whatever size comes alongside it. After it, this is the only
            // event that will say so.
            if (self.configured) self.applyPending(null);
        },
    }
}

fn onSurface(_: *wl.Surface, event: wl.Surface.Event, self: *Window) void {
    switch (event) {
        .preferred_buffer_scale => |preferred| {
            // The integer path. When a fractional scale is in use it is the
            // more precise answer to the same question, and this one is the
            // compositor rounding it for clients that cannot do better.
            if (self.fractional_scale != null) return;
            if (preferred.factor <= 0) return;

            self.pending_scale = @as(u32, @intCast(preferred.factor)) * scale_denominator;

            // Without a viewport this is what tells the compositor how many
            // pixels of buffer cover one logical unit. Surface state like the
            // viewport destination, so it lands with the next presented frame.
            self.surface.setBufferScale(preferred.factor);
            if (self.configured) self.applyPending(null);
        },
        // Which outputs the surface is shown on, and how one of them is
        // rotated. The engine renders unrotated into whatever extent the
        // configure asked for, and picks no output of its own.
        .enter, .leave, .preferred_buffer_transform => {},
    }
}

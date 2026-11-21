const std = @import("std");
const window = @import("../../../window.zig");

const wl = @import("protocol/wayland.zig");
const ext = @import("protocol/ext_session_lock_v1.zig");
const Outputs = @import("outputs.zig").Outputs;
const Wayland = @import("../Wayland.zig");

// The session lock: one lock object at a time, and the surfaces made for it.
//
// It lives inside the connection's allocation, whose address does not move,
// and so do the surface slots, which is what their listeners hold. A lock
// surface needs a listener from the moment it is made: the compositor sends
// its first configure in answer to get_lock_surface itself
// (ext_session_lock_surface_v1), and any dispatch before the window reaches
// captureInput, such as the round trip of another lock surface's
// captureInput, would otherwise deliver it to nobody. The slot keeps it until
// the window takes it.
pub const Lock = struct {
    manager: ?*ext.ExtSessionLockManagerV1 = null,

    proxy: ?*ext.ExtSessionLockV1 = null,
    state: window.SessionLock = .none,
    // Whether the present lock object was answered `locked`, which decides
    // how it may be destroyed (ext_session_lock_v1.destroy and
    // unlock_and_destroy). `state` alone does not say it once `finished`
    // follows.
    was_locked: bool = false,
    // Counts lock objects. A surface belongs to the one that was present
    // when it was made, and duplicate_output is about that one only.
    generation: u32 = 0,

    // Free while `proxy` is null. A slot is taken by createSurface and given
    // back by the window's deinit, so surfaces of a lock already let go keep
    // theirs until the application destroys them.
    surfaces: [window.max_outputs]Surface = @splat(.{}),

    pub fn deinit(self: *Lock) void {
        // A lock still held is left as it is: destroying one that was
        // answered `locked` is a protocol error, and the session staying
        // locked when this process lets go of the compositor is what the
        // protocol asks for (ext_session_lock_v1). The disconnect that
        // follows ends it on the compositor's side.
        if (self.manager) |manager| manager.destroy();
        self.manager = null;
    }

    pub fn request(self: *Lock) window.SessionLockError!void {
        const manager = self.manager orelse return error.SessionLockUnavailable;
        if (self.state != .none) return error.AlreadyLocking;
        const proxy = manager.lock() catch return error.SessionLockFailed;
        proxy.setListener(*Lock, onLock, self);
        self.proxy = proxy;
        self.state = .pending;
        self.was_locked = false;
        self.generation +%= 1;
    }

    // Destroys the lock object as its state allows, and answers whether the
    // compositor has to be synced with before anything else is risked: true
    // after an unlock of a session that is locked.
    pub fn release(self: *Lock) window.UnlockSessionError!bool {
        const proxy = self.proxy orelse return false;
        const sync = switch (self.state) {
            .none => unreachable,
            .pending => return error.LockPending,
            .locked => sync: {
                proxy.unlockAndDestroy();
                break :sync true;
            },
            // Ended by the compositor. Once answered `locked` the object
            // still goes by unlock_and_destroy (ext_session_lock_v1.finished),
            // but there is no lock left for it to undo.
            .finished => sync: {
                if (self.was_locked) proxy.unlockAndDestroy() else proxy.destroy();
                break :sync false;
            },
        };
        self.proxy = null;
        self.state = .none;
        return sync;
    }

    pub const Made = struct {
        surface: *wl.Surface,
        slot: *Surface,
    };

    pub fn createSurface(
        self: *Lock,
        compositor: *wl.Compositor,
        outputs: *const Outputs,
        output: window.OutputId,
    ) window.CreateLockSurfaceError!Made {
        const proxy = switch (self.state) {
            .pending, .locked => self.proxy.?,
            .none, .finished => return error.NotLocking,
        };
        const wl_output = outputs.proxyOf(output) orelse return error.UnknownOutput;

        var free: ?*Surface = null;
        for (&self.surfaces) |*slot| {
            if (slot.proxy == null) {
                if (free == null) free = slot;
            } else if (slot.generation == self.generation and slot.output == output) {
                return error.DuplicateOutput;
            }
        }
        const slot = free orelse {
            std.log.warn("wayland: every lock surface slot is taken", .{});
            return error.WindowCreationFailed;
        };

        // A fresh surface, so it has neither a role nor a buffer
        // (ext_session_lock_v1.error.role and already_constructed).
        const surface = compositor.createSurface() catch return error.WindowCreationFailed;
        errdefer surface.destroy();
        const lock_surface = proxy.getLockSurface(surface, wl_output) catch return error.WindowCreationFailed;
        lock_surface.setListener(*Surface, onLockSurface, slot);

        slot.* = .{ .proxy = lock_surface, .output = output, .generation = self.generation };
        return .{ .surface = surface, .slot = slot };
    }
};

pub const Configure = struct {
    serial: u32,
    width: u32,
    height: u32,
};

pub const Surface = struct {
    proxy: ?*ext.ExtSessionLockSurfaceV1 = null,
    output: window.OutputId = undefined,
    generation: u32 = 0,
    // Set by the window's captureInput, from which on configures go to it.
    window: ?*Wayland.Window = null,
    // The latest configure that came before that. Only the latest is acked:
    // acking it consumes every older one (ext_session_lock_surface_v1.ack_configure).
    early: ?Configure = null,

    pub fn ack(self: *Surface, serial: u32) void {
        self.proxy.?.ackConfigure(serial);
    }

    // Gives the slot back. The window goes with it.
    pub fn destroy(self: *Surface) void {
        if (self.proxy) |proxy| proxy.destroy();
        self.* = .{};
    }
};

fn onLock(_: *ext.ExtSessionLockV1, event: ext.ExtSessionLockV1.Event, self: *Lock) void {
    switch (event) {
        .locked => {
            self.state = .locked;
            self.was_locked = true;
        },
        .finished => self.state = .finished,
    }
}

fn onLockSurface(
    _: *ext.ExtSessionLockSurfaceV1,
    event: ext.ExtSessionLockSurfaceV1.Event,
    slot: *Surface,
) void {
    switch (event) {
        .configure => |configure| {
            const latest: Configure = .{
                .serial = configure.serial,
                .width = configure.width,
                .height = configure.height,
            };
            if (slot.window) |target| target.configureLock(latest) else slot.early = latest;
        },
    }
}

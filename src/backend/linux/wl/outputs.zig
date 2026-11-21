const std = @import("std");
const window = @import("../../../window.zig");

const wl = @import("protocol/wayland.zig");

// The outputs the compositor announces, followed for as long as the
// connection lasts.
//
// Unlike the other globals, outputs come and go while the program runs
// (wayland.xml, wl_registry: "monitor hotplugs"), so each is bound when it is
// announced and let go when it is removed, and the list is kept packed in the
// order of announcement. Listeners get this object rather than a slot,
// because a removal moves the slots after it, and find their output by the
// proxy the event came on.
//
// It lives inside the connection's allocation, whose address does not move,
// which is what its listeners hold.
pub const Outputs = struct {
    list: [window.max_outputs]window.Output = undefined,
    proxies: [window.max_outputs]*wl.Output = undefined,
    // The compositor's number for each, which global_remove names.
    globals: [window.max_outputs]u32 = undefined,
    count: usize = 0,
    // The id the next announced output gets.
    next_id: u32 = 0,

    pub fn items(self: *const Outputs) []const window.Output {
        return self.list[0..self.count];
    }

    pub fn proxyOf(self: *const Outputs, id: window.OutputId) ?*wl.Output {
        for (self.list[0..self.count], self.proxies[0..self.count]) |output, proxy| {
            if (output.id == id) return proxy;
        }
        return null;
    }

    pub fn add(self: *Outputs, registry: *wl.Registry, global: u32, advertised: u32) void {
        if (self.count == self.list.len) {
            std.log.warn("wayland: more than {d} outputs; output {d} is not followed", .{ self.list.len, global });
            return;
        }
        // An id is never given twice. Wrapping would take four billion
        // announcements, and is answered by refusing the output rather than
        // by reusing a number some window may still name.
        if (self.next_id == std.math.maxInt(u32)) {
            std.log.warn("wayland: output ids are spent; output {d} is not followed", .{global});
            return;
        }
        // The lower of what the compositor offers and what the bindings were
        // generated from, as for every other global.
        const version = @min(advertised, wl.Output.generated_version);
        const proxy = registry.bind(global, wl.Output, version) catch |err| {
            std.log.warn("wayland: cannot bind output {d}: {t}", .{ global, err });
            return;
        };
        proxy.setListener(*Outputs, onOutput, self);
        const id: window.OutputId = @fromBackingInt(self.next_id);
        self.next_id += 1;

        self.list[self.count] = .{ .id = id };
        self.proxies[self.count] = proxy;
        self.globals[self.count] = global;
        self.count += 1;
    }

    // Lets the output go if `global` is one. Anything else the registry
    // removes is not followed here.
    pub fn remove(self: *Outputs, global: u32) void {
        const index = std.mem.findScalar(u32, self.globals[0..self.count], global) orelse return;
        release(self.proxies[index]);
        self.drop(index);
    }

    pub fn deinit(self: *Outputs) void {
        for (self.proxies[0..self.count]) |proxy| release(proxy);
        self.count = 0;
    }

    fn drop(self: *Outputs, index: usize) void {
        const last = self.count - 1;
        inline for (.{ &self.list, &self.proxies, &self.globals }) |column| {
            std.mem.copyForwards(@TypeOf(column[0]), column[index..last], column[index + 1 .. self.count]);
        }
        self.count = last;
    }

    fn indexOf(self: *const Outputs, proxy: *wl.Output) ?usize {
        return std.mem.findScalar(*wl.Output, self.proxies[0..self.count], proxy);
    }
};

// wl_output.release exists from version 3. Below it there is nothing to tell
// the compositor and the proxy is only dropped.
fn release(proxy: *wl.Output) void {
    if (proxy.proxy().version() >= wl.Output.since.release)
        proxy.release()
    else
        proxy.proxy().destroy();
}

fn onOutput(proxy: *wl.Output, event: wl.Output.Event, outputs: *Outputs) void {
    switch (event) {
        // Sent once after binding, and the same for the life of the global
        // (wayland.xml, wl_output.name).
        .name => |named| {
            const index = outputs.indexOf(proxy) orelse return;
            const output = &outputs.list[index];
            const text = std.mem.span(named.name);
            if (text.len > output.name_bytes.len) {
                std.log.warn("wayland: output name of {d} bytes is longer than {d}; kept as none", .{ text.len, output.name_bytes.len });
                output.name_len = 0;
                return;
            }
            @memcpy(output.name_bytes[0..text.len], text);
            output.name_len = @intCast(text.len);
        },
        // Position, modes, scale and the description. Nothing here places or
        // scales by an output: a surface's own configure and scale events
        // already say what it is to be drawn at.
        .geometry, .mode, .done, .scale, .description => {},
    }
}

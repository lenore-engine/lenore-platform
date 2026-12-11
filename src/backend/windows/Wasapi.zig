const std = @import("std");
const windows = std.os.windows;
const types = @import("../../audio_types.zig");
const api = @import("wasapi/api.zig");
const win32 = @import("win32/api.zig");

// WASAPI output: the default render device, in shared mode, driven by its event.
//
// One thread owns every COM object from creation to release, so the caller's
// apartment is never touched. `open`, `setActive` and `close` talk to it through
// two events, and between periods it sleeps. A stopped stream signals nothing,
// so an inactive output costs no wakeups.
//
// The stream is asked for in the caller's rate and channel layout and the audio
// engine converts to the device's (AUTOCONVERTPCM). The period is the engine's,
// about 10 ms, and `Options.quantum` is not applied.
//
// A device that goes away takes its stream with it. The thread then opens the
// default device again, once a second for as long as there is none, reporting
// `.failed` meanwhile. A stream that will not start is dropped and reopened the
// same way. The output stays active through both, so a `setActive(true)` that
// answers `SetActiveFailed` means there is no stream now, and the thread keeps
// trying. A change of the default device that leaves the old one present is not
// followed: the stream stays where it is.
//
// DECIDE: IAudioClient3 offers shared-mode periods below 10 ms, at the cost of
// more wakeups and of taking only the device's own mix format, which brings
// resampling into this backend. Closes on a measured input-to-sound latency in
// a running game, against the idle and playing power draw of both.

pub const Format = types.Format;
pub const Channel = types.Channel;
pub const State = types.State;
pub const Timing = types.Timing;
pub const Render = types.Render;
pub const Options = types.Options;
pub const ActiveError = types.ActiveError;
pub const ProcessFailure = types.ProcessFailure;
pub const Error = error{
    InvalidFormat,
    InvalidQuantum,
    DeviceUnavailable,
    ThreadStartFailed,
};

// One plane for each position a speaker mask can name here.
const max_planes = 8;
// The most frames one render call is asked for. The planes are inside Output, so
// a longer period is rendered in several calls rather than allocated for.
const chunk_frames = 512;

// Wakeups that are not the device's: a stream that stopped signalling is looked
// at after this long, and a lost one is reopened this often. In milliseconds.
const stall_timeout = 500;
const reopen_interval = 1000;

const Command = enum(u8) { activate, deactivate, quit };

// Which speakers the stream has, and which plane each interleaved slot takes.
// WASAPI orders the samples of a frame by the mask's bits, not by the order the
// caller listed its planes in.
const Layout = struct {
    mask: u32,
    count: u8,
    plane_of_slot: [max_planes]u8,

    fn init(channels: []const Channel) error{InvalidFormat}!Layout {
        if (channels.len == 0 or channels.len > max_planes) return error.InvalidFormat;
        var mask: u32 = 0;
        for (channels) |channel| {
            // Mono is a layout, not a position beside the others.
            if (channel == .mono and channels.len != 1) return error.InvalidFormat;
            const bit = speaker(channel);
            if (mask & bit != 0) return error.InvalidFormat;
            mask |= bit;
        }
        var self: Layout = .{ .mask = mask, .count = @intCast(channels.len), .plane_of_slot = @splat(0) };
        for (channels, 0..) |channel, plane| {
            // The slot is the number of speakers below this one in the mask.
            self.plane_of_slot[@popCount(mask & (speaker(channel) - 1))] = @intCast(plane);
        }
        return self;
    }

    fn speaker(channel: Channel) u32 {
        return switch (channel) {
            .mono, .front_center => api.SPEAKER_FRONT_CENTER,
            .front_left => api.SPEAKER_FRONT_LEFT,
            .front_right => api.SPEAKER_FRONT_RIGHT,
            .low_frequency => api.SPEAKER_LOW_FREQUENCY,
            .rear_left => api.SPEAKER_BACK_LEFT,
            .rear_right => api.SPEAKER_BACK_RIGHT,
            .side_left => api.SPEAKER_SIDE_LEFT,
            .side_right => api.SPEAKER_SIDE_RIGHT,
        };
    }
};

// The COM side of one open device. Lives on the audio thread.
const Stream = struct {
    client: *api.IAudioClient,
    renderer: *api.IAudioRenderClient,
    clock: *api.IAudioClock,
    clock_frequency: u64,
    buffer_frames: u32,
    latency_seconds: f64,

    // `samples` is signalled whenever the buffer has room for another period.
    fn open(rate: u32, layout: Layout, samples: api.HANDLE) error{DeviceUnavailable}!Stream {
        var object: ?*anyopaque = null;
        try check("create the device enumerator", api.CoCreateInstance(&api.CLSID_MMDeviceEnumerator, null, api.CLSCTX_ALL, &api.IID_IMMDeviceEnumerator, &object));
        const enumerator: *api.IMMDeviceEnumerator = @ptrCast(@alignCast(object.?));
        defer _ = enumerator.vtable.Release(enumerator);

        var found: ?*api.IMMDevice = null;
        try check("find an output device", enumerator.vtable.GetDefaultAudioEndpoint(enumerator, api.data_flow_render, api.role_console, &found));
        const device = found.?;
        defer _ = device.vtable.Release(device);

        try check("activate the output device", device.vtable.Activate(device, &api.IID_IAudioClient, api.CLSCTX_ALL, null, &object));
        const client: *api.IAudioClient = @ptrCast(@alignCast(object.?));
        errdefer _ = client.vtable.Release(client);

        const block: u16 = @as(u16, layout.count) * @sizeOf(f32);
        const format: api.WAVEFORMATEXTENSIBLE = .{
            .channels = layout.count,
            .samples_per_second = rate,
            .bytes_per_second = rate * block,
            .block_align = block,
            .bits_per_sample = @bitSizeOf(f32),
            .valid_bits_per_sample = @bitSizeOf(f32),
            .channel_mask = layout.mask,
            .sub_format = api.SUBTYPE_IEEE_FLOAT,
        };
        const flags = api.STREAMFLAGS_EVENTCALLBACK | api.STREAMFLAGS_AUTOCONVERTPCM | api.STREAMFLAGS_SRC_DEFAULT_QUALITY;
        // A zero duration asks for the smallest buffer the engine's period
        // allows.
        try check("initialize the stream", client.vtable.Initialize(client, api.SHAREMODE_SHARED, flags, 0, 0, &format, null));
        try check("set the buffer event", client.vtable.SetEventHandle(client, samples));

        var buffer_frames: u32 = 0;
        try check("read the buffer size", client.vtable.GetBufferSize(client, &buffer_frames));
        var latency: i64 = 0;
        try check("read the stream latency", client.vtable.GetStreamLatency(client, &latency));

        try check("get the render service", client.vtable.GetService(client, &api.IID_IAudioRenderClient, &object));
        const renderer: *api.IAudioRenderClient = @ptrCast(@alignCast(object.?));
        errdefer _ = renderer.vtable.Release(renderer);

        try check("get the clock service", client.vtable.GetService(client, &api.IID_IAudioClock, &object));
        const clock: *api.IAudioClock = @ptrCast(@alignCast(object.?));
        errdefer _ = clock.vtable.Release(clock);
        var frequency: u64 = 0;
        try check("read the clock frequency", clock.vtable.GetFrequency(clock, &frequency));

        return .{
            .client = client,
            .renderer = renderer,
            .clock = clock,
            .clock_frequency = frequency,
            .buffer_frames = buffer_frames,
            .latency_seconds = @as(f64, @floatFromInt(latency)) * 1e-7,
        };
    }

    // Reset drops what the device still held, so the next start plays what is
    // rendered then and not the tail rendered before the stop. It can fail only
    // on a stream that is not stopped or is already lost, and the next fill
    // finds the second.
    fn stop(self: *Stream) bool {
        if (self.client.vtable.Stop(self.client) < 0) return false;
        _ = self.client.vtable.Reset(self.client);
        return true;
    }

    fn close(self: *Stream) void {
        _ = self.client.vtable.Stop(self.client);
        _ = self.clock.vtable.Release(self.clock);
        _ = self.renderer.vtable.Release(self.renderer);
        _ = self.client.vtable.Release(self.client);
        self.* = undefined;
    }

    fn check(what: []const u8, result: api.HRESULT) error{DeviceUnavailable}!void {
        if (result >= 0) return;
        std.log.err("wasapi: cannot {s}: HRESULT 0x{x:0>8}", .{ what, @as(u32, @bitCast(result)) });
        return error.DeviceUnavailable;
    }
};

// Open in final storage: the audio thread retains this address until close
// returns. Do not copy or move an open Output. open/close/setActive require
// caller-side serialization; state and processFailure may be read from any
// thread during its open lifetime. close must not race those readers.
pub const Output = struct {
    thread: std.Thread,
    // Auto-reset events: a command is waiting, the thread has answered it, and
    // the device has room.
    command_ready: api.HANDLE,
    reply_ready: api.HANDLE,
    samples_wanted: api.HANDLE,
    // Written before `command_ready` is signalled, read after it is waited for.
    command: Command,
    // Written before `reply_ready` is signalled, read after it is waited for.
    succeeded: bool,
    rate: u32,
    layout: Layout,
    render: Render,
    context: ?*anyopaque,
    last_state: std.atomic.Value(c_int),
    process_failure: std.atomic.Value(u8),
    planes: [max_planes][chunk_frames]f32,

    pub fn open(self: *Output, options: Options) Error!void {
        const layout = try Layout.init(options.format.channels);
        // The byte rate of the widest layout has to fit the format's u32.
        if (options.format.rate == 0 or options.format.rate > std.math.maxInt(u32) / (max_planes * @sizeOf(f32)))
            return error.InvalidFormat;
        if (options.quantum == 0) return error.InvalidQuantum;

        const command_ready = try createEvent();
        errdefer windows.CloseHandle(command_ready);
        const reply_ready = try createEvent();
        errdefer windows.CloseHandle(reply_ready);
        const samples_wanted = try createEvent();
        errdefer windows.CloseHandle(samples_wanted);

        self.* = .{
            .thread = undefined,
            .command_ready = command_ready,
            .reply_ready = reply_ready,
            .samples_wanted = samples_wanted,
            .command = .activate,
            .succeeded = false,
            .rate = options.format.rate,
            .layout = layout,
            .render = options.render,
            .context = options.context,
            .last_state = .init(@backingInt(State.connecting)),
            .process_failure = .init(@backingInt(ProcessFailure.none)),
            .planes = undefined,
        };
        self.thread = std.Thread.spawn(.{}, run, .{self}) catch return error.ThreadStartFailed;
        _ = win32.WaitForSingleObject(reply_ready, win32.INFINITE);
        if (!self.succeeded) {
            self.thread.join();
            return error.DeviceUnavailable;
        }
    }

    pub fn close(self: *Output) void {
        self.send(.quit);
        self.thread.join();
        windows.CloseHandle(self.samples_wanted);
        windows.CloseHandle(self.reply_ready);
        windows.CloseHandle(self.command_ready);
        self.* = undefined;
    }

    // Deactivate when idle so the device stops waking the thread.
    pub fn setActive(self: *Output, active: bool) ActiveError!void {
        self.send(if (active) .activate else .deactivate);
        _ = win32.WaitForSingleObject(self.reply_ready, win32.INFINITE);
        if (!self.succeeded) return error.SetActiveFailed;
    }

    pub fn state(self: *const Output) State {
        return @fromBackingInt(self.last_state.load(.acquire));
    }

    // Sticky until close; reports realtime failures without logging or locking.
    pub fn processFailure(self: *const Output) ProcessFailure {
        return @fromBackingInt(self.process_failure.load(.acquire));
    }

    fn createEvent() Error!api.HANDLE {
        return win32.CreateEventW(null, .FALSE, .FALSE, null) orelse error.ThreadStartFailed;
    }

    fn send(self: *Output, command: Command) void {
        self.command = command;
        _ = win32.SetEvent(self.command_ready);
    }

    fn reply(self: *Output, succeeded: bool) void {
        self.succeeded = succeeded;
        _ = win32.SetEvent(self.reply_ready);
    }

    fn setState(self: *Output, next: State) void {
        self.last_state.store(@backingInt(next), .release);
    }

    fn fail(self: *Output, failure: ProcessFailure) void {
        self.process_failure.store(@backingInt(failure), .release);
    }

    fn run(self: *Output) void {
        if (api.CoInitializeEx(null, api.COINIT_MULTITHREADED) < 0) return self.reply(false);
        defer api.CoUninitialize();

        var stream: ?Stream = self.reopen() orelse return self.reply(false);
        defer if (stream) |*open_stream| open_stream.close();

        // The scheduler class audio threads are registered under. Without it
        // the thread runs at normal priority, which is audible only under load.
        var task_index: api.DWORD = 0;
        const task = api.AvSetMmThreadCharacteristicsW(std.unicode.utf8ToUtf16LeStringLiteral("Pro Audio"), &task_index);
        defer if (task) |registered| {
            _ = api.AvRevertMmThreadCharacteristics(registered);
        };
        if (task == null) std.log.warn("wasapi: cannot register the audio thread with MMCSS", .{});
        self.reply(true);

        // Invariant: while active, an open stream is a started one.
        var active = true;
        const handles = [_]api.HANDLE{ self.command_ready, self.samples_wanted };
        while (true) {
            const timeout: api.DWORD = if (!active)
                win32.INFINITE
            else if (stream != null)
                stall_timeout
            else
                reopen_interval;
            switch (api.WaitForMultipleObjects(handles.len, &handles, .FALSE, timeout)) {
                win32.WAIT_OBJECT_0 => switch (self.command) {
                    .quit => return,
                    .activate => {
                        if (!active) {
                            if (stream) |*open_stream| {
                                if (!self.start(open_stream)) {
                                    open_stream.close();
                                    stream = null;
                                }
                            } else stream = self.reopen();
                            active = true;
                        }
                        self.reply(stream != null);
                    },
                    .deactivate => {
                        const stopped = if (stream) |*open_stream| open_stream.stop() else true;
                        if (stopped) {
                            active = false;
                            // Without a stream the state stays `.failed`.
                            if (stream != null) self.setState(.paused);
                        }
                        self.reply(stopped);
                    },
                },
                // The buffer event, or the stall timeout looking after it.
                win32.WAIT_OBJECT_0 + 1, api.WAIT_TIMEOUT => {
                    if (!active) continue;
                    if (stream) |*open_stream| {
                        if (lost(self.fill(open_stream))) {
                            open_stream.close();
                            stream = null;
                            self.setState(.failed);
                        }
                    } else stream = self.reopen();
                },
                // Only an invalid handle fails this wait.
                else => |result| std.debug.panic("wasapi: wait returned {d}", .{result}),
            }
        }
    }

    // Opens the default device and starts it, or answers null with the state at
    // `.failed`.
    fn reopen(self: *Output) ?Stream {
        var stream = Stream.open(self.rate, self.layout, self.samples_wanted) catch {
            self.setState(.failed);
            return null;
        };
        if (self.start(&stream)) return stream;
        stream.close();
        return null;
    }

    // Fills the buffer before starting, so the first period plays what was
    // rendered rather than whatever the buffer held.
    fn start(self: *Output, stream: *Stream) bool {
        if (self.fill(stream) < 0 or stream.client.vtable.Start(stream.client) < 0) {
            self.setState(.failed);
            return false;
        }
        self.setState(.streaming);
        return true;
    }

    fn lost(result: api.HRESULT) bool {
        return result == api.AUDCLNT_E_DEVICE_INVALIDATED or
            result == api.AUDCLNT_E_RESOURCES_INVALIDATED or
            result == api.AUDCLNT_E_SERVICE_NOT_RUNNING;
    }

    // Renders into all the room the device has. Returns the failing HRESULT, or
    // zero. Allocates, locks and logs nothing.
    fn fill(self: *Output, stream: *Stream) api.HRESULT {
        var padding: u32 = 0;
        const asked = stream.client.vtable.GetCurrentPadding(stream.client, &padding);
        if (asked < 0) return asked;
        const available = stream.buffer_frames -| padding;
        if (available == 0) return 0;

        var data: ?[*]u8 = null;
        const got = stream.renderer.vtable.GetBuffer(stream.renderer, available, &data);
        // A lost device is not a failure of the buffer: the caller reopens.
        if (got < 0) {
            if (!lost(got)) self.fail(.invalid_buffer);
            return got;
        }
        if (data == null or @intFromPtr(data.?) % @alignOf(f32) != 0) {
            self.fail(.invalid_buffer);
            return stream.renderer.vtable.ReleaseBuffer(stream.renderer, available, api.BUFFERFLAGS_SILENT);
        }
        const output: [*]f32 = @ptrCast(@alignCast(data.?));

        var position: u64 = 0;
        var counter: u64 = 0;
        const snapshot: ?Timing = if (stream.clock.vtable.GetPosition(stream.clock, &position, &counter) < 0 or stream.clock_frequency == 0) failed: {
            self.fail(.time_query_failed);
            break :failed null;
        } else .{
            .now_ns = @intCast(counter * 100),
            .graph_seconds = @as(f64, @floatFromInt(position)) / @as(f64, @floatFromInt(stream.clock_frequency)),
            .delay_seconds = stream.latency_seconds,
            .queued_frames = padding,
            .buffered_frames = 0,
        };

        const count: usize = self.layout.count;
        var done: u32 = 0;
        while (done < available) {
            const frames: u32 = @min(available - done, chunk_frames);
            var planes: [max_planes][]f32 = undefined;
            for (planes[0..count], self.planes[0..count]) |*plane, *storage| plane.* = storage[0..frames];

            var timing = snapshot;
            if (timing) |*value| value.queued_frames += done;
            self.render(self.context, planes[0..count], frames, timing);

            const interleaved = output[done * count ..][0 .. frames * count];
            for (self.layout.plane_of_slot[0..count], 0..) |plane, slot| {
                for (planes[plane], 0..) |sample, frame| interleaved[frame * count + slot] = sample;
            }
            done += frames;
        }

        const released = stream.renderer.vtable.ReleaseBuffer(stream.renderer, available, 0);
        if (released < 0) self.fail(.queue_failed);
        return released;
    }
};

test "a layout interleaves in the order of the speaker mask" {
    const layout = try Layout.init(&.{ .side_right, .front_right, .front_left, .low_frequency });
    try std.testing.expectEqual(0x1 | 0x2 | 0x8 | 0x400, layout.mask);
    try std.testing.expectEqualSlices(u8, &.{ 2, 1, 3, 0 }, layout.plane_of_slot[0..4]);
    try std.testing.expectError(error.InvalidFormat, Layout.init(&.{}));
    try std.testing.expectError(error.InvalidFormat, Layout.init(&.{ .front_left, .front_left }));
    try std.testing.expectError(error.InvalidFormat, Layout.init(&.{ .mono, .front_left }));
    // Two names for one speaker cannot both be planes.
    try std.testing.expectError(error.InvalidFormat, Layout.init(&.{ .mono, .front_center }));
}

test "fill renders the free room in chunks, interleaves it and reports failures" {
    const Fake = struct {
        client: api.IAudioClient,
        renderer: api.IAudioRenderClient,
        clock: api.IAudioClock,
        samples: [2 * 1200]f32 = @splat(0),
        padding: u32 = 100,
        padding_result: api.HRESULT = 0,
        buffer_result: api.HRESULT = 0,
        position_result: api.HRESULT = 0,
        release_result: api.HRESULT = 0,
        released: u32 = 0,
        calls: u32 = 0,
        rendered: u32 = 0,
        last_queued: u64 = 0,
        timed: bool = false,

        const Self = @This();

        fn getCurrentPadding(client: *api.IAudioClient, frames: *u32) callconv(.winapi) api.HRESULT {
            const self: *Self = @fieldParentPtr("client", client);
            frames.* = self.padding;
            return self.padding_result;
        }
        fn getBuffer(renderer: *api.IAudioRenderClient, _: u32, data: *?[*]u8) callconv(.winapi) api.HRESULT {
            const self: *Self = @fieldParentPtr("renderer", renderer);
            data.* = @ptrCast(&self.samples);
            return self.buffer_result;
        }
        fn releaseBuffer(renderer: *api.IAudioRenderClient, frames: u32, _: api.DWORD) callconv(.winapi) api.HRESULT {
            const self: *Self = @fieldParentPtr("renderer", renderer);
            self.released = frames;
            return self.release_result;
        }
        fn getPosition(clock: *api.IAudioClock, position: *u64, counter: ?*u64) callconv(.winapi) api.HRESULT {
            const self: *Self = @fieldParentPtr("clock", clock);
            position.* = 96000;
            counter.?.* = 5;
            return self.position_result;
        }
        // Plane 0 is written positive and plane 1 negative, numbered by frame.
        fn render(context: ?*anyopaque, planes: []const []f32, frames: u32, timing: ?Timing) void {
            const self: *Self = @ptrCast(@alignCast(context.?));
            self.calls += 1;
            self.timed = timing != null;
            if (timing) |value| self.last_queued = value.queued_frames;
            for (0..frames) |i| {
                const number: f32 = @floatFromInt(self.rendered + i + 1);
                planes[0][i] = number;
                planes[1][i] = -number;
            }
            self.rendered += frames;
        }
    };
    var client_table: std.meta.Child(@FieldType(api.IAudioClient, "vtable")) = undefined;
    client_table.GetCurrentPadding = Fake.getCurrentPadding;
    var renderer_table: std.meta.Child(@FieldType(api.IAudioRenderClient, "vtable")) = undefined;
    renderer_table.GetBuffer = Fake.getBuffer;
    renderer_table.ReleaseBuffer = Fake.releaseBuffer;
    var clock_table: std.meta.Child(@FieldType(api.IAudioClock, "vtable")) = undefined;
    clock_table.GetPosition = Fake.getPosition;

    var fake: Fake = .{
        .client = .{ .vtable = &client_table },
        .renderer = .{ .vtable = &renderer_table },
        .clock = .{ .vtable = &clock_table },
    };
    var stream: Stream = .{
        .client = &fake.client,
        .renderer = &fake.renderer,
        .clock = &fake.clock,
        .clock_frequency = 48000,
        .buffer_frames = 1300,
        .latency_seconds = 0.01,
    };
    var output: Output = undefined;
    // The right plane first, so interleaving has to swap them.
    output.layout = try Layout.init(&.{ .front_right, .front_left });
    output.render = Fake.render;
    output.context = &fake;
    output.process_failure = .init(@backingInt(ProcessFailure.none));

    try std.testing.expectEqual(0, output.fill(&stream));
    try std.testing.expectEqual(3, fake.calls);
    try std.testing.expectEqual(1200, fake.rendered);
    try std.testing.expectEqual(1200, fake.released);
    try std.testing.expectEqual(100 + 2 * chunk_frames, fake.last_queued);
    try std.testing.expectEqualSlices(f32, &.{ -1, 1, -2, 2 }, fake.samples[0..4]);
    try std.testing.expectEqualSlices(f32, &.{ -1200, 1200 }, fake.samples[2398..]);

    fake.padding = 1300;
    try std.testing.expectEqual(0, output.fill(&stream));
    try std.testing.expectEqual(3, fake.calls);

    fake.padding = 1290;
    fake.position_result = -1;
    try std.testing.expectEqual(0, output.fill(&stream));
    try std.testing.expect(!fake.timed);
    try std.testing.expectEqual(10, fake.released);
    try std.testing.expectEqual(.time_query_failed, output.processFailure());

    // A device lost at GetBuffer is reported to the caller, not as a failure.
    fake.buffer_result = api.AUDCLNT_E_DEVICE_INVALIDATED;
    try std.testing.expect(Output.lost(output.fill(&stream)));
    try std.testing.expectEqual(.time_query_failed, output.processFailure());
    fake.buffer_result = 0;

    fake.release_result = -1;
    try std.testing.expectEqual(-1, output.fill(&stream));
    try std.testing.expectEqual(.queue_failed, output.processFailure());

    fake.padding_result = api.AUDCLNT_E_DEVICE_INVALIDATED;
    try std.testing.expect(Output.lost(output.fill(&stream)));
}

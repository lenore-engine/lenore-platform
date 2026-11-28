const std = @import("std");
const pw = @import("pw/client.zig");
const pod = @import("pw/format.zig");

pub const Format = pod.AudioFormat;
pub const Channel = pod.Channel;
pub const State = pw.State;
pub const Error = pw.LoadError || pod.Error || error{
    InvalidQuantum,
    LoopCreationFailed,
    LoopStartFailed,
    PropertiesCreationFailed,
    StreamCreationFailed,
    StreamConnectFailed,
};
pub const ActiveError = error{SetActiveFailed};
pub const ProcessFailure = enum(u8) { none, invalid_buffer, time_query_failed, queue_failed };

// pipewire/stream.h:291-411 (PipeWire 1.6.9): now is nanoseconds;
// graph ticks and delay use rate.num/rate.denom seconds per tick. queued and
// buffered are stream frames, because this backend sets pw_buffer.size in frames.
pub const Timing = struct {
    now_ns: i64,
    graph_seconds: f64,
    delay_seconds: f64,
    queued_frames: u64,
    buffered_frames: u64,
};

// Runs on PipeWire's realtime data thread. Must fill every sample and must not
// allocate, lock, block, or call into Output. Plane slices live only during this
// call. Timing is the graph snapshot without extrapolation, or null if the time
// query failed or returned a zero rate; rendering continues in either case.
pub const Render = *const fn (context: ?*anyopaque, planes: []const []f32, frames: u32, timing: ?Timing) void;
pub const Options = struct {
    name: [:0]const u8,
    format: Format,
    quantum: u32,
    render: Render,
    context: ?*anyopaque = null,
};

// Open in final storage: callbacks retain this address until close returns.
// Do not copy or move an open Output. open/close/setActive require caller-side
// serialization; state and processFailure may be read from any thread during
// its open lifetime. close must not race those readers.
pub const Output = struct {
    library: std.DynLib,
    api: pw.Client,
    loop: *pw.ThreadLoop,
    stream: *pw.Stream,
    channels: usize,
    render: Render,
    context: ?*anyopaque,
    last_state: std.atomic.Value(i32),
    process_failure: std.atomic.Value(u8),

    pub fn open(self: *Output, options: Options) Error!void {
        const format = try pod.EnumFormat.init(options.format);
        if (options.quantum == 0) return error.InvalidQuantum;
        var latency_buffer: [32]u8 = undefined;
        // Two u32 decimal values, slash and terminator fit in 32 bytes.
        const latency = std.fmt.bufPrintSentinel(&latency_buffer, "{d}/{d}", .{ options.quantum, options.format.rate }, 0) catch return error.InvalidQuantum;
        var library = std.DynLib.open("libpipewire-0.3.so.0") catch return error.LibraryMissing;
        errdefer library.close();
        const api = try pw.Client.load(&library);
        api.pw_init(null, null);
        errdefer api.pw_deinit();
        const loop = api.pw_thread_loop_new(options.name, null) orelse return error.LoopCreationFailed;
        errdefer api.pw_thread_loop_destroy(loop);
        self.* = .{
            .library = library,
            .api = api,
            .loop = loop,
            .stream = undefined,
            .channels = options.format.channels.len,
            .render = options.render,
            .context = options.context,
            .last_state = .init(@backingInt(State.unconnected)),
            .process_failure = .init(@backingInt(ProcessFailure.none)),
        };
        if (api.pw_thread_loop_start(loop) < 0) return error.LoopStartFailed;
        errdefer api.pw_thread_loop_stop(loop);

        // thread-loop.h:46-65 requires the lock for associated objects;
        // stop runs only after this defer unlocks (thread-loop.h:40-42).
        api.pw_thread_loop_lock(loop);
        defer api.pw_thread_loop_unlock(loop);
        const items = [_]pw.DictItem{
            .{ .key = "media.type", .value = "Audio" },
            .{ .key = "media.category", .value = "Playback" },
            .{ .key = "node.name", .value = options.name.ptr },
            .{ .key = "node.latency", .value = latency.ptr },
        };
        const dict: pw.Dict = .{ .flags = 0, .n_items = items.len, .items = &items };
        const props = api.pw_properties_new_dict(&dict) orelse return error.PropertiesCreationFailed;
        // stream.h:516 transfers props ownership. PipeWire 1.6.9
        // src/pipewire/stream.c:1558-1595 also frees props on failure.
        self.stream = api.pw_stream_new_simple(api.pw_thread_loop_get_loop(loop), options.name, props, &events, self) orelse return error.StreamCreationFailed;
        errdefer api.pw_stream_destroy(self.stream);
        const params = [_]*const pw.Pod{@ptrCast(format.pod())};
        // PipeWire 1.6.9 src/pipewire/stream.c: add_param allocates
        // sizeof(struct param) + SPA_POD_SIZE(param) and copies the POD, so
        // format may be local. pw_stream_connect ignores add_param's result:
        // a malformed POD can be dropped without an error. format.zig is therefore
        // tested word for word against the SPA C builder.
        if (api.pw_stream_connect(self.stream, .output, pw.id_any, pw.autoconnect | pw.map_buffers | pw.rt_process, &params, params.len) < 0)
            return error.StreamConnectFailed;
    }

    pub fn close(self: *Output) void {
        self.api.pw_thread_loop_lock(self.loop);
        self.api.pw_stream_destroy(self.stream);
        self.api.pw_thread_loop_unlock(self.loop);
        self.api.pw_thread_loop_stop(self.loop);
        self.api.pw_thread_loop_destroy(self.loop);
        self.api.pw_deinit();
        self.library.close();
        self.* = undefined;
    }

    // Deactivate when idle so PipeWire can stop scheduling the stream.
    pub fn setActive(self: *Output, active: bool) ActiveError!void {
        self.api.pw_thread_loop_lock(self.loop);
        defer self.api.pw_thread_loop_unlock(self.loop);
        if (self.api.pw_stream_set_active(self.stream, active) < 0) return error.SetActiveFailed;
    }

    pub fn state(self: *const Output) State {
        return @fromBackingInt(self.last_state.load(.acquire));
    }

    // Sticky until close; reports realtime failures without logging or locking.
    pub fn processFailure(self: *const Output) ProcessFailure {
        return @fromBackingInt(self.process_failure.load(.acquire));
    }

    fn fail(self: *Output, failure: ProcessFailure) void {
        self.process_failure.store(@backingInt(failure), .release);
    }

    const events: pw.StreamEvents = .{ .state_changed = stateChanged, .process = process };

    fn stateChanged(data: ?*anyopaque, _: State, next: State, _: ?[*:0]const u8) callconv(.c) void {
        const self: *Output = @ptrCast(@alignCast(data.?));
        self.last_state.store(@backingInt(next), .release);
    }

    // stream.h:473-475,598-619 and thread-loop.h:64-67: the RT callback
    // takes no loop lock; time/dequeue/queue are explicitly RT safe.
    fn process(data: ?*anyopaque) callconv(.c) void {
        const self: *Output = @ptrCast(@alignCast(data.?));
        const buffer = self.api.pw_stream_dequeue_buffer(self.stream) orelse return;
        const datas = buffer.buffer.datas[0..buffer.buffer.n_datas];
        // Invalid buffers carry no stale audio: clear all available chunks,
        // skip rendering and still queue the buffer. Also reject unaligned
        // planes and absent chunks before constructing any f32 slice.
        buffer.size = 0;
        for (datas) |d| if (d.chunk) |chunk| {
            chunk.* = .{ .offset = 0, .size = 0, .stride = 4, .flags = 0 };
        };
        defer {
            if (self.api.pw_stream_queue_buffer(self.stream, buffer) < 0) self.fail(.queue_failed);
        }
        if (datas.len != self.channels) {
            self.fail(.invalid_buffer);
            return;
        }
        // With no suggestion, fill the smallest plane to its capacity.
        var frames: u64 = if (buffer.requested != 0) buffer.requested else std.math.maxInt(u32);
        for (datas) |d| {
            if (d.data == null or d.chunk == null or @intFromPtr(d.data.?) % @alignOf(f32) != 0) {
                self.fail(.invalid_buffer);
                return;
            }
            frames = @min(frames, d.maxsize / @sizeOf(f32));
        }
        var time: pw.Time = std.mem.zeroes(pw.Time);
        const timing: ?Timing = if (self.api.pw_stream_get_time_n(self.stream, &time, @sizeOf(pw.Time)) < 0 or time.rate.num == 0 or time.rate.denom == 0) failed: {
            self.fail(.time_query_failed);
            break :failed null;
        } else valid: {
            const seconds_per_tick = @as(f64, @floatFromInt(time.rate.num)) / @as(f64, @floatFromInt(time.rate.denom));
            break :valid .{
                .now_ns = time.now,
                .graph_seconds = @as(f64, @floatFromInt(time.ticks)) * seconds_per_tick,
                .delay_seconds = @as(f64, @floatFromInt(time.delay)) * seconds_per_tick,
                .queued_frames = time.queued,
                .buffered_frames = time.buffered,
            };
        };
        var planes: [pod.max_channels][]f32 = undefined;
        const count: u32 = @intCast(frames);
        for (datas, 0..) |d, i| {
            const samples: [*]f32 = @ptrCast(@alignCast(d.data.?));
            planes[i] = samples[0..count];
        }
        self.render(self.context, planes[0..self.channels], count, timing);
        for (datas) |d| d.chunk.?.size = count * @sizeOf(f32);
        buffer.size = count;
    }
};

test "process clamps all planes, returns invalid buffers, and reports RT failures" {
    const Harness = struct {
        buffer: pw.Buffer = undefined,
        available: bool = true,
        time_result: c_int = 0,
        queue_result: c_int = 0,
        queued: usize = 0,
        rendered: usize = 0,
        frames: u32 = 0,
        timing: ?Timing = null,
        rate: pw.Fraction = .{ .num = 2, .denom = 48000 },

        fn from(stream: *pw.Stream) *@This() {
            return @ptrCast(@alignCast(stream));
        }
        fn dequeue(stream: *pw.Stream) callconv(.c) ?*pw.Buffer {
            const h = from(stream);
            return if (h.available) &h.buffer else null;
        }
        fn queue(stream: *pw.Stream, buffer: *pw.Buffer) callconv(.c) c_int {
            const h = from(stream);
            std.debug.assert(buffer == &h.buffer);
            h.queued += 1;
            return h.queue_result;
        }
        fn getTime(stream: *pw.Stream, time: *pw.Time, size: usize) callconv(.c) c_int {
            std.debug.assert(size == @sizeOf(pw.Time));
            time.* = std.mem.zeroes(pw.Time);
            time.rate = from(stream).rate;
            time.ticks = 24000;
            time.delay = -240;
            return from(stream).time_result;
        }
        fn render(context: ?*anyopaque, planes: []const []f32, frames: u32, timing: ?Timing) void {
            const h: *@This() = @ptrCast(@alignCast(context.?));
            h.rendered += 1;
            h.frames = frames;
            h.timing = timing;
            for (planes) |plane| {
                std.debug.assert(plane.len == frames);
                @memset(plane, 0.25);
            }
        }
    };
    var h: Harness = .{};
    var samples: [2][4]f32 = @splat(@splat(0));
    var chunks: [2]pw.Chunk = undefined;
    var datas: [2]pw.Data = @splat(std.mem.zeroes(pw.Data));
    for (&datas, &samples, &chunks, 0..) |*d, *plane, *chunk, i| {
        d.data = plane;
        d.chunk = chunk;
        d.maxsize = if (i == 0) 16 else 8;
    }
    var spa_buffer: pw.SpaBuffer = .{ .n_metas = 0, .n_datas = 2, .metas = null, .datas = &datas };
    h.buffer = .{ .buffer = &spa_buffer, .requested = std.math.maxInt(u64), .size = 0, .time = 0, .user_data = null };
    var output: Output = undefined;
    output.api.pw_stream_dequeue_buffer = Harness.dequeue;
    output.api.pw_stream_queue_buffer = Harness.queue;
    output.api.pw_stream_get_time_n = Harness.getTime;
    output.stream = @ptrCast(&h);
    output.channels = 2;
    output.context = &h;
    output.render = Harness.render;
    output.process_failure = .init(@backingInt(ProcessFailure.none));

    Output.process(&output);
    try std.testing.expectEqual(2, h.frames);
    try std.testing.expectEqual(1, h.queued);
    try std.testing.expectEqual(2, h.buffer.size);
    try std.testing.expectEqual(8, chunks[0].size);
    try std.testing.expectEqual(4, chunks[1].stride);
    try std.testing.expectEqual(1.0, h.timing.?.graph_seconds);
    try std.testing.expectEqual(-0.01, h.timing.?.delay_seconds);
    try std.testing.expectEqual(0.25, samples[1][1]);
    try std.testing.expectEqual(0, samples[1][2]);
    h.buffer.requested = 1;
    Output.process(&output);
    try std.testing.expectEqual(1, h.frames);
    h.buffer.requested = 0;
    Output.process(&output);
    try std.testing.expectEqual(2, h.frames);

    spa_buffer.n_datas = 1;
    Output.process(&output);
    try std.testing.expectEqual(.invalid_buffer, output.processFailure());
    try std.testing.expectEqual(0, h.buffer.size);
    spa_buffer.n_datas = 2;
    datas[1].data = null;
    Output.process(&output);
    try std.testing.expectEqual(0, chunks[0].size);
    datas[1].data = &samples[1];
    datas[1].chunk = null;
    Output.process(&output);
    datas[1].chunk = &chunks[1];
    h.time_result = -1;
    Output.process(&output);
    try std.testing.expectEqual(.time_query_failed, output.processFailure());
    try std.testing.expectEqual(4, h.rendered);
    try std.testing.expectEqual(null, h.timing);
    try std.testing.expectEqual(2, h.buffer.size);
    try std.testing.expectEqual(8, chunks[0].size);
    try std.testing.expectEqual(7, h.queued);
    h.time_result = 0;
    for ([_]pw.Fraction{ .{ .num = 0, .denom = 48000 }, .{ .num = 2, .denom = 0 } }, 0..) |rate, i| {
        h.rate = rate;
        Output.process(&output);
        try std.testing.expectEqual(5 + i, h.rendered);
        try std.testing.expectEqual(null, h.timing);
        try std.testing.expectEqual(.time_query_failed, output.processFailure());
        try std.testing.expectEqual(2, h.buffer.size);
    }
    h.rate = .{ .num = 2, .denom = 48000 };
    Output.process(&output);
    try std.testing.expect(h.timing != null);
    try std.testing.expectEqual(.time_query_failed, output.processFailure());
    h.queue_result = -1;
    Output.process(&output);
    try std.testing.expectEqual(.queue_failed, output.processFailure());
    h.available = false;
    Output.process(&output);
    try std.testing.expectEqual(11, h.queued);
}

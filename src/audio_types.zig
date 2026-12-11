// What an audio output is spoken to in, the same for every backend. A backend
// adds its own error set and nothing else of its surface.

// SPA_AUDIO_MAX_CHANNELS (spa/param/audio/raw.h): the positions PipeWire's
// stream description can hold. A backend may accept fewer.
pub const max_channels = 64;

// The position a plane plays from. The numbers are SPA_AUDIO_CHANNEL_*
// (spa/param/audio/raw.h), read by compiling that header, which the PipeWire
// backend sends as they are; another backend maps them by name.
pub const Channel = enum(u32) {
    mono = 2,
    front_left = 3,
    front_right = 4,
    front_center = 5,
    low_frequency = 6,
    side_left = 7,
    side_right = 8,
    rear_left = 12,
    rear_right = 13,
};

// A stream format: the sample rate, and the position of each channel in plane
// order. The channel count is the length of `channels`, so the two cannot
// disagree.
pub const Format = struct {
    rate: u32,
    channels: []const Channel,
};

// pipewire/stream.h numbering, which its callbacks deliver as a C int.
pub const State = enum(c_int) { failed = -1, unconnected = 0, connecting = 1, paused = 2, streaming = 3 };

pub const ActiveError = error{SetActiveFailed};
pub const ProcessFailure = enum(u8) { none, invalid_buffer, time_query_failed, queue_failed };

// `now_ns` is the monotonic clock at the snapshot. `graph_seconds` is the
// position of the clock driving the output and `delay_seconds` what lies
// between a queued frame's turn and the speaker. `queued_frames` and
// `buffered_frames` are stream frames still ahead of the one being rendered.
pub const Timing = struct {
    now_ns: i64,
    graph_seconds: f64,
    delay_seconds: f64,
    queued_frames: u64,
    buffered_frames: u64,
};

// Runs on the backend's realtime thread. Must fill every sample and must not
// allocate, lock, block, or call into Output. Plane slices live only during this
// call. Timing is the snapshot without extrapolation, or null if the time query
// failed; rendering continues in either case.
pub const Render = *const fn (context: ?*anyopaque, planes: []const []f32, frames: u32, timing: ?Timing) void;

pub const Options = struct {
    name: [:0]const u8,
    format: Format,
    // The frames per period asked for. A backend whose period is the system's
    // to choose renders whatever count that period holds.
    quantum: u32,
    render: Render,
    context: ?*anyopaque = null,
};

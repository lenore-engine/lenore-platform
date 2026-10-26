const std = @import("std");

// Hand declarations from PipeWire 1.6.9. Opaque types expose no C layout.
// pipewire/stream.h: Stream and Control; pipewire/loop.h: Loop;
// pipewire/thread-loop.h: ThreadLoop; pipewire/properties.h: Properties;
// spa/pod/pod.h: Pod; spa/pod/command.h: Command; spa/buffer/meta.h: Meta.
pub const Stream = opaque {};
pub const Loop = opaque {};
pub const ThreadLoop = opaque {};
pub const Properties = opaque {};
pub const Pod = opaque {};
pub const Command = opaque {};
pub const Control = opaque {};
pub const Meta = opaque {};

// pipewire/stream.h:246; pipewire/port.h:42 aliases spa/utils/defs.h:93.
pub const State = enum(c_int) { failed = -1, unconnected = 0, connecting = 1, paused = 2, streaming = 3 };
pub const Direction = enum(c_int) { input = 0, output = 1 };
// pipewire/stream.h:463-475; pipewire/core.h:60.
pub const autoconnect: u32 = 1 << 0;
pub const map_buffers: u32 = 1 << 2;
pub const rt_process: u32 = 1 << 4;
pub const id_any: u32 = 0xffffffff;
// pipewire/stream.h:418.
pub const version_stream_events: u32 = 2;

// pipewire/stream.h:417. All fields, including unused callbacks, preserve ABI.
pub const StreamEvents = extern struct {
    version: u32 = version_stream_events,
    destroy: ?*const fn (?*anyopaque) callconv(.c) void = null,
    state_changed: ?*const fn (?*anyopaque, State, State, ?[*:0]const u8) callconv(.c) void = null,
    control_info: ?*const fn (?*anyopaque, u32, *const Control) callconv(.c) void = null,
    io_changed: ?*const fn (?*anyopaque, u32, ?*anyopaque, u32) callconv(.c) void = null,
    param_changed: ?*const fn (?*anyopaque, u32, ?*const Pod) callconv(.c) void = null,
    add_buffer: ?*const fn (?*anyopaque, *Buffer) callconv(.c) void = null,
    remove_buffer: ?*const fn (?*anyopaque, *Buffer) callconv(.c) void = null,
    process: ?*const fn (?*anyopaque) callconv(.c) void = null,
    drained: ?*const fn (?*anyopaque) callconv(.c) void = null,
    command: ?*const fn (?*anyopaque, *const Command) callconv(.c) void = null,
    trigger_done: ?*const fn (?*anyopaque) callconv(.c) void = null,
};

// pipewire/stream.h:256.
pub const Buffer = extern struct {
    buffer: *SpaBuffer,
    user_data: ?*anyopaque,
    size: u64,
    requested: u64,
    time: u64,
};
// spa/buffer/buffer.h:94.
pub const SpaBuffer = extern struct {
    n_metas: u32,
    n_datas: u32,
    metas: ?*Meta,
    datas: [*]Data,
};
// spa/buffer/buffer.h:68.
pub const Data = extern struct {
    type: u32,
    flags: u32,
    fd: i64,
    mapoffset: u32,
    maxsize: u32,
    data: ?*anyopaque,
    chunk: ?*Chunk,
};
// spa/buffer/buffer.h:52.
pub const Chunk = extern struct { offset: u32, size: u32, stride: i32, flags: i32 };
// spa/utils/defs.h:119.
pub const Fraction = extern struct { num: u32, denom: u32 };
// pipewire/stream.h:377.
pub const Time = extern struct {
    now: i64,
    rate: Fraction,
    ticks: u64,
    delay: i64,
    queued: u64,
    buffered: u64,
    queued_buffers: u32,
    avail_buffers: u32,
    size: u64,
};
// spa/utils/dict.h:34,42.
pub const DictItem = extern struct { key: [*:0]const u8, value: [*:0]const u8 };
pub const Dict = extern struct { flags: u32, n_items: u32, items: [*]const DictItem };

pub const LoadError = error{ LibraryMissing, SymbolMissing };

pub const Client = struct {
    // pipewire/pipewire.h:55; thread-loop.h:98-127;
    // properties.h:43; stream.h:514-565,598-626.
    pw_init: *const fn (?*c_int, ?*?[*]?[*:0]u8) callconv(.c) void,
    pw_deinit: *const fn () callconv(.c) void,
    pw_thread_loop_new: *const fn ([*:0]const u8, ?*const Dict) callconv(.c) ?*ThreadLoop,
    pw_thread_loop_destroy: *const fn (*ThreadLoop) callconv(.c) void,
    pw_thread_loop_start: *const fn (*ThreadLoop) callconv(.c) c_int,
    pw_thread_loop_stop: *const fn (*ThreadLoop) callconv(.c) void,
    pw_thread_loop_lock: *const fn (*ThreadLoop) callconv(.c) void,
    pw_thread_loop_unlock: *const fn (*ThreadLoop) callconv(.c) void,
    pw_thread_loop_get_loop: *const fn (*ThreadLoop) callconv(.c) *Loop,
    pw_properties_new_dict: *const fn (*const Dict) callconv(.c) ?*Properties,
    pw_stream_new_simple: *const fn (*Loop, [*:0]const u8, *Properties, *const StreamEvents, ?*anyopaque) callconv(.c) ?*Stream,
    pw_stream_connect: *const fn (*Stream, Direction, u32, u32, [*]const *const Pod, u32) callconv(.c) c_int,
    pw_stream_destroy: *const fn (*Stream) callconv(.c) void,
    pw_stream_set_active: *const fn (*Stream, bool) callconv(.c) c_int,
    pw_stream_dequeue_buffer: *const fn (*Stream) callconv(.c) ?*Buffer,
    pw_stream_queue_buffer: *const fn (*Stream, *Buffer) callconv(.c) c_int,
    pw_stream_get_time_n: *const fn (*Stream, *Time, usize) callconv(.c) c_int,

    pub fn load(library: *std.DynLib) LoadError!Client {
        var self: Client = undefined;
        inline for (@typeInfo(Client).@"struct".field_names, @typeInfo(Client).@"struct".field_types) |name, T| {
            @field(self, name) = library.lookup(T, name ++ "") orelse return error.SymbolMissing;
        }
        return self;
    }
};

test "all hand-bound C struct sizes, alignments and offsets match headers" {
    try @import("pw-reference").expectLayouts(@This());
}

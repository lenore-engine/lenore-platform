const std = @import("std");

// The format a PipeWire audio stream offers when it connects, written as SPA
// POD words.
//
// SPA is header-only. Its builders are `static inline` C, and the variadic one
// they all call, `spa_pod_builder_add`, comes out of translate-c as an extern
// declaration that libpipewire does not export, so it cannot be linked. A POD
// is a wire format rather than an API, and the words are written here directly,
// in the order `spa_format_audio_raw_build` writes them
// (spa/param/audio/raw-utils.h, PipeWire 1.6.9).
//
// Every POD is a header of two u32, the body size in bytes and the type,
// followed by the body padded to 8 bytes (spa/pod/pod.h, SPA_POD_ALIGN). The
// format is an object: its body is the object type and the parameter id, then a
// series of properties, each a key, a flags word and a child POD.

// SPA_TYPE_* (spa/utils/type.h).
const type_id: u32 = 3;
const type_int: u32 = 4;
const type_array: u32 = 13;
const type_object: u32 = 15;
const type_object_format: u32 = 0x40003;

// SPA_PARAM_EnumFormat (spa/param/param.h): the formats a stream can take, of
// which the server picks one and answers with SPA_PARAM_Format.
const param_enum_format: u32 = 3;

// SPA_FORMAT_* keys (spa/param/format.h).
const key_media_type: u32 = 1;
const key_media_subtype: u32 = 2;
const key_audio_format: u32 = 0x10001;
const key_audio_rate: u32 = 0x10003;
const key_audio_channels: u32 = 0x10004;
const key_audio_position: u32 = 0x10005;

// SPA_MEDIA_TYPE_audio, SPA_MEDIA_SUBTYPE_raw (spa/param/format.h).
const media_type_audio: u32 = 1;
const media_subtype_raw: u32 = 1;

// SPA_AUDIO_FORMAT_F32P (spa/param/audio/raw.h), the only sample format offered.
// It is the format raw.h aliases as SPA_AUDIO_FORMAT_DSP_F32, and the mixer
// renders one plane per channel, so nothing on this side interleaves.
const audio_format_f32_planar: u32 = 0x206;

// SPA_AUDIO_MAX_CHANNELS (spa/param/audio/raw.h): the positions
// `spa_audio_info_raw` can hold.
pub const max_channels = 64;

// Where a channel is meant to be heard (SPA_AUDIO_CHANNEL_*,
// spa/param/audio/raw.h). The values are assigned by the C enum and were read by
// compiling that header, not counted.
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

pub const Error = error{InvalidFormat};

// A stream format: the sample rate, and the position of each channel in plane
// order. The channel count is the length of `channels`, so the two cannot
// disagree.
pub const AudioFormat = struct {
    rate: u32,
    channels: []const Channel,
};

// The object's own header and body take 4 words. Each Id or Int property takes
// 6: key, flags, the child header, the value and one word of padding, and there
// are five (media type, subtype, sample format, rate, channel count). The
// position property is key, flags, the array header and the array's child
// header, then a word per channel, padded to an even count; 64 is even.
const capacity = 4 + 5 * 6 + 6 + max_channels;

pub const EnumFormat = struct {
    words: [capacity]u32 align(8),
    len: u32,

    // Rejects what `spa_format_audio_raw_build` would silently drop rather than
    // send: a zero rate or channel count, and more channels than SPA has
    // positions for. A rate is an Int on the wire, so it also has to fit in i32.
    pub fn init(format: AudioFormat) Error!EnumFormat {
        if (format.rate == 0 or format.rate > std.math.maxInt(i32)) return error.InvalidFormat;
        if (format.channels.len == 0 or format.channels.len > max_channels) return error.InvalidFormat;
        const count: u32 = @intCast(format.channels.len);

        // Every index below is in bounds by the count of `capacity`, given the
        // channel limit just checked.
        var self: EnumFormat = .{ .words = undefined, .len = 0 };
        var at: usize = 0;
        const w = &self.words;

        // The object body size is known only at the end.
        w[at..][0..4].* = .{ 0, type_object, type_object_format, param_enum_format };
        at += 4;

        const scalars = [_][3]u32{
            .{ key_media_type, type_id, media_type_audio },
            .{ key_media_subtype, type_id, media_subtype_raw },
            .{ key_audio_format, type_id, audio_format_f32_planar },
            .{ key_audio_rate, type_int, format.rate },
            .{ key_audio_channels, type_int, count },
        };
        for (scalars) |s| {
            w[at..][0..6].* = .{ s[0], 0, @sizeOf(u32), s[1], s[2], 0 };
            at += 6;
        }

        // The array body is its child header followed by the elements, so its
        // size counts that header but not the padding after the last element.
        w[at..][0..6].* = .{ key_audio_position, 0, 8 + 4 * count, type_array, @sizeOf(u32), type_id };
        at += 6;
        for (format.channels) |channel| {
            w[at] = @backingInt(channel);
            at += 1;
        }
        if (at % 2 != 0) {
            w[at] = 0;
            at += 1;
        }

        w[0] = @intCast((at - 2) * @sizeOf(u32));
        self.len = @intCast(at);
        return self;
    }

    // The POD as `pw_stream_connect` takes it. Points into `self`, which must
    // outlive the call.
    pub fn pod(self: *const EnumFormat) *align(8) const anyopaque {
        return &self.words;
    }

    pub fn bytes(self: *const EnumFormat) []align(8) const u8 {
        return std.mem.sliceAsBytes(self.words[0..self.len]);
    }
};

test "EnumFormat matches the SPA C builder and rejects invalid formats" {
    try @import("pw-reference").expectFormats(@This());
}

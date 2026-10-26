const std = @import("std");
extern fn lenore_pw_layout(c_uint, c_uint) usize;
extern fn lenore_pw_format(*anyopaque, usize, u32, [*]const u32, u32) usize;

pub fn expectLayouts(comptime pw: type) !void {
    // Type order must match the struct ids in pw_reference.c.
    const types = .{ pw.StreamEvents, pw.Buffer, pw.SpaBuffer, pw.Data, pw.Chunk, pw.Fraction, pw.Time, pw.DictItem, pw.Dict };
    inline for (types, 0..) |T, id| {
        try std.testing.expectEqual(lenore_pw_layout(id, 0), @sizeOf(T));
        try std.testing.expectEqual(lenore_pw_layout(id, 1), @alignOf(T));
        inline for (@typeInfo(T).@"struct".field_names, 0..) |name, member| {
            try std.testing.expectEqual(lenore_pw_layout(id, @intCast(member + 2)), @offsetOf(T, name));
        }
    }
}

pub fn expectFormats(comptime pod: type) !void {
    var positions: [pod.max_channels]pod.Channel = undefined;
    var raw_positions: [pod.max_channels]u32 = undefined;
    const channels = [_]pod.Channel{ .front_left, .front_right, .front_center, .low_frequency, .side_left, .side_right, .rear_left, .rear_right, .mono };
    for (&positions, &raw_positions, 0..) |*position, *raw, i| {
        position.* = channels[i % channels.len];
        raw.* = @backingInt(position.*);
    }
    for ([_]usize{ 1, 2, 3, 6, 64 }) |count| {
        // Zeroed padding lets the complete byte comparison check odd arrays.
        var reference: [1024]u8 align(8) = @splat(0);
        const size = lenore_pw_format(&reference, reference.len, 48000, &raw_positions, @intCast(count));
        const actual = try pod.EnumFormat.init(.{ .rate = 48000, .channels = positions[0..count] });
        try std.testing.expectEqualSlices(u8, reference[0..size], actual.bytes());
    }
    const too_many: [pod.max_channels + 1]pod.Channel = @splat(.mono);
    for ([_]u32{ 0, 0x80000000, 0xffffffff }) |rate| {
        try std.testing.expectError(error.InvalidFormat, pod.EnumFormat.init(.{ .rate = rate, .channels = positions[0..2] }));
    }
    try std.testing.expectError(error.InvalidFormat, pod.EnumFormat.init(.{ .rate = 48000, .channels = &.{} }));
    try std.testing.expectError(error.InvalidFormat, pod.EnumFormat.init(.{ .rate = 48000, .channels = &too_many }));
    _ = try pod.EnumFormat.init(.{ .rate = std.math.maxInt(i32), .channels = positions[0..1] });
}

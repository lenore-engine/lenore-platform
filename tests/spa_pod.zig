const std = @import("std");
const pod = @import("lenore-platform").spa_pod;

const testing = std.testing;

fn words(comptime list: anytype) [list.len * 4]u8 {
    var out: [list.len * 4]u8 = undefined;
    inline for (list, 0..) |value, index| {
        out[index * 4 ..][0..4].* = @bitCast(@as(u32, value));
    }
    return out;
}

test "basic values are written as a size, a type, the value and padding to eight" {
    var buffer: [64]u8 = undefined;
    var writer: pod.Writer = .{ .buffer = &buffer };
    try writer.int(-2);
    try writer.id(7);
    try writer.boolean(true);
    try writer.none();
    try testing.expectEqualSlices(u8, &words(.{
        4, 4, 0xfffffffe, 0,
        4, 3, 7,          0,
        4, 2, 1,          0,
        0, 1,
    }), writer.written());
}

test "a string counts its nul and is padded after it" {
    var buffer: [64]u8 = undefined;
    var writer: pod.Writer = .{ .buffer = &buffer };
    try writer.string("abc");
    try writer.string("1234567");
    try writer.string("12345678");
    try testing.expectEqual(16 + 16 + 24, writer.len);

    var reader: pod.Reader = .{ .bytes = writer.written() };
    try testing.expectEqualStrings("abc", try (try reader.next()).string());
    try testing.expectEqualStrings("1234567", try (try reader.next()).string());
    try testing.expectEqualStrings("12345678", try (try reader.next()).string());
    try testing.expect(reader.done());
}

test "what is written reads back, containers and all" {
    var buffer: [256]u8 = undefined;
    var writer: pod.Writer = .{ .buffer = &buffer };
    const outer = try writer.beginStruct();
    try writer.int(41);
    const inner = try writer.beginStruct();
    try writer.string("key");
    try writer.none();
    try writer.end(inner);
    try writer.array(.float, f32, &.{ 0.25, 0.5, 1.0 });
    const object = try writer.beginObject(0x40002, 2);
    try writer.property(0x10004);
    try writer.boolean(false);
    try writer.property(0x10008);
    try writer.array(.float, f32, &.{0.125});
    try writer.end(object);
    try writer.end(outer);
    try testing.expectEqual(0, writer.len % 8);

    var top: pod.Reader = .{ .bytes = writer.written() };
    var fields = try (try top.next()).fields();
    try testing.expect(top.done());
    try testing.expectEqual(41, try (try fields.next()).int());

    var nested = try (try fields.next()).fields();
    try testing.expectEqualStrings("key", try (try nested.next()).string());
    try testing.expectEqual(pod.Type.none, (try nested.next()).type);
    try testing.expect(nested.done());

    const floats = try (try fields.next()).array();
    try testing.expectEqual(3, floats.len());
    try testing.expectEqual(0.5, try floats.float(1));

    const read = try (try fields.next()).object();
    try testing.expectEqual(0x40002, read.type);
    try testing.expectEqual(2, read.id);
    var properties = read.properties;
    const mute = (try properties.next()).?;
    try testing.expectEqual(0x10004, mute.key);
    try testing.expectEqual(false, try mute.value.boolean());
    const volumes = (try properties.next()).?;
    try testing.expectEqual(0x10008, volumes.key);
    try testing.expectEqual(0.125, try (try volumes.value.array()).float(0));
    try testing.expectEqual(null, try properties.next());
    try testing.expect(fields.done());
}

test "a value is read only as the type and the size it has" {
    const int_bytes = words(.{ 4, 4, 9, 0 });
    var reader: pod.Reader = .{ .bytes = &int_bytes };
    const value = try reader.next();
    try testing.expectEqual(9, try value.int());
    try testing.expectError(error.Malformed, value.id());
    try testing.expectError(error.Malformed, value.float());
    try testing.expectError(error.Malformed, value.string());
    try testing.expectError(error.Malformed, value.fields());
    try testing.expectError(error.Malformed, value.object());
    try testing.expectError(error.Malformed, value.array());

    // An Int that says it is eight bytes long.
    const wide = words(.{ 8, 4, 9, 0 });
    reader = .{ .bytes = &wide };
    try testing.expectError(error.Malformed, (try reader.next()).int());

    // Any value but zero is true.
    const truth = words(.{ 4, 2, 0xff00, 0 });
    reader = .{ .bytes = &truth };
    try testing.expectEqual(true, try (try reader.next()).boolean());
}

test "a size past what is there is refused, and so is missing padding" {
    // A header alone, cut short.
    var reader: pod.Reader = .{ .bytes = &words(.{4}) };
    try testing.expectError(error.Truncated, reader.next());

    // The size says more than follows.
    reader = .{ .bytes = &words(.{ 12, 4, 1, 2 }) };
    try testing.expectError(error.Truncated, reader.next());

    // The largest size there is.
    reader = .{ .bytes = &words(.{ 0xffffffff, 8, 0, 0 }) };
    try testing.expectError(error.Truncated, reader.next());

    // The value is there and its padding is not.
    reader = .{ .bytes = &words(.{ 4, 4, 1 }) };
    try testing.expectError(error.Truncated, reader.next());
    try testing.expectEqual(0, reader.at);
}

test "a string without its nul, and an empty one, are refused" {
    var reader: pod.Reader = .{ .bytes = &words(.{ 4, 8, 0x64636261, 0 }) };
    try testing.expectError(error.Malformed, (try reader.next()).string());

    reader = .{ .bytes = &words(.{ 0, 8 }) };
    try testing.expectError(error.Malformed, (try reader.next()).string());

    // A nul inside: the text ends at the first.
    reader = .{ .bytes = &words(.{ 4, 8, 0x00630061, 0 }) };
    try testing.expectEqualStrings("a", try (try reader.next()).string());
}

test "an array's children must fill it exactly" {
    // Two floats and half of a third.
    var reader: pod.Reader = .{ .bytes = &words(.{ 18, 13, 4, 6, 0, 0, 0, 0 }) };
    try testing.expectError(error.Malformed, (try reader.next()).array());

    // Children of no size, and bytes that claim to be some.
    reader = .{ .bytes = &words(.{ 12, 13, 0, 6, 0, 0 }) };
    try testing.expectError(error.Malformed, (try reader.next()).array());

    // Children of no size and none of them.
    reader = .{ .bytes = &words(.{ 8, 13, 0, 6 }) };
    try testing.expectEqual(0, (try (try reader.next()).array()).len());

    // No room for the child's size and type.
    reader = .{ .bytes = &words(.{ 4, 13, 4, 0 }) };
    try testing.expectError(error.Truncated, (try reader.next()).array());

    // Ints are not read as floats.
    reader = .{ .bytes = &words(.{ 12, 13, 4, 4, 5, 0 }) };
    const ints = try (try reader.next()).array();
    try testing.expectEqual(1, ints.len());
    try testing.expectError(error.Malformed, ints.float(0));
}

test "an object's property cut short ends the walk with an error" {
    // The object's own two words are missing.
    var reader: pod.Reader = .{ .bytes = &words(.{ 4, 15, 0x40002, 0 }) };
    try testing.expectError(error.Truncated, (try reader.next()).object());

    // A key and flags with no value after them.
    reader = .{ .bytes = &words(.{ 16, 15, 0x40002, 2, 0x10004, 0 }) };
    var object = try (try reader.next()).object();
    try testing.expectError(error.Truncated, object.properties.next());

    // Half a key.
    reader = .{ .bytes = &words(.{ 12, 15, 0x40002, 2, 0x10004, 0 }) };
    object = try (try reader.next()).object();
    try testing.expectError(error.Truncated, object.properties.next());
}

test "writing stops at the end of the buffer" {
    var buffer: [20]u8 = undefined;
    var writer: pod.Writer = .{ .buffer = &buffer };
    try writer.int(1);
    try testing.expectError(error.NoSpace, writer.int(2));
    try testing.expectError(error.NoSpace, writer.string("a long enough string"));
}

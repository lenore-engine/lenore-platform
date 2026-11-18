const std = @import("std");
const platform = @import("lenore-platform");

const testing = std.testing;

fn extent(width: u32, height: u32) platform.Extent2D {
    return .{ .width = width, .height = height };
}

// The most pixels whose bytes a signed 32-bit pool size still counts.
const largest: u32 = std.math.maxInt(i32) / 4;

test "one pixel for each of the extent is accepted" {
    try platform.validatePixels(extent(1, 1), 1);
    try platform.validatePixels(extent(2561, 1601), 2561 * 1601);
}

test "a length that is not the extent's is refused" {
    try testing.expectError(error.InvalidPixels, platform.validatePixels(extent(4, 4), 15));
    try testing.expectError(error.InvalidPixels, platform.validatePixels(extent(4, 4), 17));
    try testing.expectError(error.InvalidPixels, platform.validatePixels(extent(4, 4), 0));
}

test "an empty extent is refused, even with nothing to match it" {
    try testing.expectError(error.InvalidPixels, platform.validatePixels(extent(0, 4), 0));
    try testing.expectError(error.InvalidPixels, platform.validatePixels(extent(4, 0), 0));
    try testing.expectError(error.InvalidPixels, platform.validatePixels(extent(0, 0), 0));
}

test "the pool size bounds the picture at its last pixel" {
    try platform.validatePixels(extent(largest, 1), largest);
    try testing.expectError(error.InvalidPixels, platform.validatePixels(extent(largest + 1, 1), largest + 1));
}

test "the widest extent is refused without its byte count wrapping" {
    // Its pixel count fits in 64 bits and four times it does not, so a check
    // made on the bytes would wrap and could pass.
    // A length that matches needs a 64-bit usize.
    if (@sizeOf(usize) < 8) return error.SkipZigTest;
    const side = std.math.maxInt(u32);
    const count: usize = @intCast(@as(u64, side) * side);
    try testing.expectError(error.InvalidPixels, platform.validatePixels(extent(side, side), count));
}

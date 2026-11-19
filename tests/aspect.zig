const std = @import("std");
const platform = @import("lenore-platform");

const testing = std.testing;

fn fit(width: u32, height: u32, aspect_width: u31, aspect_height: u31) [2]u32 {
    const fitted = platform.fitAspect(.{ .width = width, .height = height }, .{ .width = aspect_width, .height = aspect_height });
    return .{ fitted.width, fitted.height };
}

test "a size of the proportions already is kept" {
    try testing.expectEqual([2]u32{ 1600, 900 }, fit(1600, 900, 16, 9));
    try testing.expectEqual([2]u32{ 800, 800 }, fit(800, 800, 1, 1));
}

test "the axis that runs out first decides and the other is shrunk" {
    // Too wide: the height decides.
    try testing.expectEqual([2]u32{ 800, 600 }, fit(1200, 600, 4, 3));
    // Too tall: the width decides.
    try testing.expectEqual([2]u32{ 600, 450 }, fit(600, 900, 4, 3));
}

test "the shrunk side is rounded down, so the result stays inside" {
    // 1000 * 3 / 7 = 428.57.
    try testing.expectEqual([2]u32{ 1000, 428 }, fit(1000, 1000, 7, 3));
    const fitted = fit(1001, 999, 3, 7);
    try testing.expect(fitted[0] <= 1001 and fitted[1] <= 999);
}

test "a side never reaches zero" {
    try testing.expectEqual([2]u32{ 1, 1 }, fit(1, 1, 10000, 1));
    try testing.expectEqual([2]u32{ 100, 1 }, fit(100, 100, 1000, 1));
}

test "an aspect with a zero side keeps nothing" {
    try testing.expectEqual([2]u32{ 640, 480 }, fit(640, 480, 0, 1));
    try testing.expectEqual([2]u32{ 640, 480 }, fit(640, 480, 1, 0));
}

test "the largest sides do not overflow the products" {
    const max = std.math.maxInt(u32);
    const ratio = std.math.maxInt(u31);
    // (2^32 - 1) / (2^31 - 1) is a hair over two.
    const fitted = fit(max, max, ratio, 1);
    try testing.expectEqual(@as(u32, max), fitted[0]);
    try testing.expectEqual(@as(u32, 2), fitted[1]);
}

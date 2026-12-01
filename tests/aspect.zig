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

fn request(current: [2]u32, proposed: [2]u32, aspect_width: u31, aspect_height: u31) [2]u32 {
    const taken = platform.fitRequest(
        .{ .width = current[0], .height = current[1] },
        .{ .width = proposed[0], .height = proposed[1] },
        .{ .width = aspect_width, .height = aspect_height },
    );
    return .{ taken.width, taken.height };
}

test "a wider proposal with the height as it was grows the height with it" {
    try testing.expectEqual([2]u32{ 800, 450 }, request(.{ 640, 360 }, .{ 800, 360 }, 16, 9));
}

test "a taller proposal with the width as it was grows the width with it" {
    try testing.expectEqual([2]u32{ 711, 400 }, request(.{ 640, 360 }, .{ 640, 400 }, 16, 9));
}

test "a narrower or shorter proposal shrinks the other side with it" {
    try testing.expectEqual([2]u32{ 480, 270 }, request(.{ 640, 360 }, .{ 480, 360 }, 16, 9));
    try testing.expectEqual([2]u32{ 568, 320 }, request(.{ 640, 360 }, .{ 640, 320 }, 16, 9));
}

test "a proposal that moved both sides or neither is fitted inside" {
    try testing.expectEqual([2]u32{ 800, 450 }, request(.{ 640, 360 }, .{ 800, 900 }, 16, 9));
    try testing.expectEqual([2]u32{ 640, 360 }, request(.{ 640, 360 }, .{ 640, 360 }, 16, 9));
}

test "a request never takes a side to zero or past a u32" {
    try testing.expectEqual([2]u32{ 100, 1 }, request(.{ 50, 1 }, .{ 100, 1 }, 1000, 1));
    const max = std.math.maxInt(u32);
    const taken = request(.{ 1, 1 }, .{ max, 1 }, 1, std.math.maxInt(u31));
    try testing.expectEqual(@as(u32, max), taken[0]);
    try testing.expectEqual(@as(u32, max), taken[1]);
}

test "an aspect with a zero side takes the proposal as it is" {
    try testing.expectEqual([2]u32{ 800, 360 }, request(.{ 640, 360 }, .{ 800, 360 }, 0, 9));
}

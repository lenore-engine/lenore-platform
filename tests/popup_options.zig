const std = @import("std");
const platform = @import("lenore-platform");

const testing = std.testing;

fn options(width: u32, height: u32, rect_width: u31, rect_height: u31) platform.PopupOptions {
    return .{
        .rect = .{ .x = 0, .y = 120, .width = rect_width, .height = rect_height },
        .anchor = .top_right,
        .gravity = .bottom_right,
        .size = .{ .width = width, .height = height },
    };
}

test "a popup with a size and a rectangle to hang from is accepted" {
    try options(380, 240, 44, 20).validate();
    try options(1, 1, 1, 1).validate();
}

test "a zero size on either axis is refused" {
    try testing.expectError(error.InvalidPopupSize, options(0, 240, 44, 20).validate());
    try testing.expectError(error.InvalidPopupSize, options(380, 0, 44, 20).validate());
    try testing.expectError(error.InvalidPopupSize, options(0, 0, 44, 20).validate());
}

test "a rectangle with a zero side is refused" {
    try testing.expectError(error.InvalidPopupSize, options(380, 240, 0, 20).validate());
    try testing.expectError(error.InvalidPopupSize, options(380, 240, 44, 0).validate());
}

test "where the rectangle is does not matter to validation" {
    var negative = options(380, 240, 44, 20);
    negative.rect.x = -10;
    negative.rect.y = -10;
    try negative.validate();
}

test "the defaults slide on both axes and grab" {
    const defaults = options(380, 240, 44, 20);
    try testing.expect(defaults.adjustment.slide_x and defaults.adjustment.slide_y);
    try testing.expect(!defaults.adjustment.flip_x and !defaults.adjustment.flip_y);
    try testing.expect(!defaults.adjustment.resize_x and !defaults.adjustment.resize_y);
    try testing.expect(defaults.grab);
}

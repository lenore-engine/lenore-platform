const std = @import("std");
const platform = @import("lenore-platform");

const testing = std.testing;

fn options(anchor: platform.Edges, width: u32, height: u32) platform.LayerOptions {
    return .{
        .layer = .top,
        .namespace = "test",
        .anchor = anchor,
        .size = .{ .width = width, .height = height },
    };
}

test "a fixed size needs no anchor" {
    try options(.{}, 320, 48).validate();
    try options(.{ .top = true, .left = true }, 320, 48).validate();
}

test "a zero axis is accepted only between both of its edges" {
    try options(.{ .left = true, .right = true }, 0, 48).validate();
    try options(.{ .top = true, .bottom = true }, 48, 0).validate();
    try options(.{ .top = true, .bottom = true, .left = true, .right = true }, 0, 0).validate();
}

test "a zero width with one horizontal edge or none is refused" {
    try testing.expectError(error.InvalidLayerSize, options(.{}, 0, 48).validate());
    try testing.expectError(error.InvalidLayerSize, options(.{ .left = true }, 0, 48).validate());
    try testing.expectError(error.InvalidLayerSize, options(.{ .right = true }, 0, 48).validate());
    try testing.expectError(error.InvalidLayerSize, options(.{ .top = true, .bottom = true }, 0, 48).validate());
}

test "a zero height with one vertical edge or none is refused" {
    try testing.expectError(error.InvalidLayerSize, options(.{}, 48, 0).validate());
    try testing.expectError(error.InvalidLayerSize, options(.{ .top = true }, 48, 0).validate());
    try testing.expectError(error.InvalidLayerSize, options(.{ .bottom = true }, 48, 0).validate());
    try testing.expectError(error.InvalidLayerSize, options(.{ .left = true, .right = true }, 48, 0).validate());
}

test "each axis is checked on its own" {
    try testing.expectError(
        error.InvalidLayerSize,
        options(.{ .left = true, .right = true, .top = true }, 0, 0).validate(),
    );
}

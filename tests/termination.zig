const std = @import("std");
const platform = @import("lenore-platform");

const testing = std.testing;

test "SIGTERM is read by the next wait as a request to close" {
    var host = platform.Platform.init() catch return error.SkipZigTest;
    defer host.deinit();
    try testing.expect(!host.terminationRequested());

    // The handler runs before `raise` returns, so the byte is in the pipe and
    // the wait finds it without sleeping.
    try std.posix.raise(.TERM);
    host.pollEvents();
    try testing.expect(host.terminationRequested());
}

test "a platform made after one that was asked to close starts clear" {
    var host = platform.Platform.init() catch return error.SkipZigTest;
    defer host.deinit();
    try testing.expect(!host.terminationRequested());
}

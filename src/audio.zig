const builtin = @import("builtin");
const backend = switch (builtin.target.os.tag) {
    .linux => @import("backend/linux/PipeWire.zig"),
    .windows => @import("backend/windows/Wasapi.zig"),
    else => @compileError("lenore-platform has no audio backend for " ++ @tagName(builtin.target.os.tag)),
};

pub const Output = backend.Output;
pub const Format = backend.Format;
pub const Channel = backend.Channel;
pub const Options = backend.Options;
pub const Render = backend.Render;
pub const Timing = backend.Timing;
pub const State = backend.State;
pub const Error = backend.Error;
pub const ActiveError = backend.ActiveError;
pub const ProcessFailure = backend.ProcessFailure;

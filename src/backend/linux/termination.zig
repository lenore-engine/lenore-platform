// SIGTERM and SIGINT as a request to close: what a session logout, `kill` or
// Ctrl-C in the terminal sends. Without a handler their default action ends
// the process where it stands, and nothing after it runs: no drain of the
// device, no `defer`.
//
// A self-pipe rather than a signalfd. A signalfd sees a signal only while it
// is blocked, and a signal sent to the process goes to any thread that does
// not block it (signal(7)): a thread started before the platform (an `Io`
// worker, an audio thread) would take the default action and end the process.
// A handler is process-wide whichever thread the signal lands on. It writes
// one byte, which wakes the platform's wait, and the wait reads it back.
//
// A second signal while the first is being answered takes the default action,
// so a teardown that hangs can still be interrupted.
const std = @import("std");
const linux = std.os.linux;
const posix = std.posix;

const signals = [_]posix.SIG{ .TERM, .INT };

// Process-wide, as signal dispositions are. `installs` counts platforms, so
// the second one shares what the first installed.
var installs: u32 = 0;
var pipe: [2]posix.fd_t = .{ -1, -1 };
var previous: [signals.len]posix.Sigaction = undefined;
var requested: std.atomic.Value(bool) = .init(false);

pub const InstallError = error{TerminationPipeFailed};

pub fn install() InstallError!void {
    if (installs != 0) {
        installs += 1;
        return;
    }
    var fds: [2]posix.fd_t = undefined;
    if (linux.errno(linux.pipe2(&fds, .{ .NONBLOCK = true, .CLOEXEC = true })) != .SUCCESS)
        return error.TerminationPipeFailed;
    pipe = fds;
    requested.store(false, .release);

    const action: posix.Sigaction = .{
        .handler = .{ .handler = handle },
        .mask = std.mem.zeroes(posix.sigset_t),
        .flags = 0,
    };
    for (signals, &previous) |signal, *old| posix.sigaction(signal, &action, old);
    installs = 1;
}

pub fn uninstall() void {
    std.debug.assert(installs != 0);
    installs -= 1;
    if (installs != 0) return;
    for (signals, &previous) |signal, *old| posix.sigaction(signal, old, null);
    for (pipe) |fd| _ = linux.close(fd);
    pipe = .{ -1, -1 };
}

// What the wait watches; -1 when nothing is installed, which `ppoll` skips.
pub fn descriptor() posix.fd_t {
    return pipe[0];
}

// Empties the pipe and says whether a signal asked to close.
pub fn take() bool {
    var bytes: [16]u8 = undefined;
    while (pipe[0] >= 0) {
        const rc = linux.read(pipe[0], &bytes, bytes.len);
        if (linux.errno(rc) != .SUCCESS or rc == 0) break;
    }
    return requested.load(.acquire);
}

pub fn requestedClose() bool {
    return requested.load(.acquire);
}

// Async-signal-safe only: an atomic swap, sigaction, raise and a raw write
// that touches no errno. The signal is blocked while this runs, so a raise
// here is delivered, with the default action, as the handler returns.
fn handle(signal: posix.SIG) callconv(.c) void {
    if (requested.swap(true, .acq_rel)) {
        const default: posix.Sigaction = .{
            .handler = .{ .handler = posix.SIG.DFL },
            .mask = std.mem.zeroes(posix.sigset_t),
            .flags = 0,
        };
        posix.sigaction(signal, &default, null);
        posix.raise(signal) catch {};
        return;
    }
    const byte: [1]u8 = .{1};
    _ = linux.write(pipe[1], &byte, 1);
}

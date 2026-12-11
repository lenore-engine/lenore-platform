// Ctrl-C, Ctrl-Break and the closing of the console, a logoff or a shutdown as
// a request to close. Left to the default handler each of them ends the process
// where it stands, and nothing after it runs: no drain of the device, no
// `defer`. The counterpart of `backend/linux/termination.zig`.
//
// The system calls the handler on a thread of its own, so it sets a flag and
// signals an event the platform's wait includes.
//
// For Ctrl-C and Ctrl-Break, answering TRUE leaves the process running. For the
// other three the system ends the process as soon as the handler returns
// (HandlerRoutine, wincon), so the handler does not return: it sleeps while the
// main thread tears down and exits, and the system's own time limit ends a
// teardown that hangs.
//
// A second Ctrl-C while the first is being answered is passed on to the default
// handler, so a teardown that hangs can still be interrupted.
//
// Only a process with a console is sent these. A windowed process is told of a
// logoff by WM_QUERYENDSESSION instead, which nothing here answers.
const std = @import("std");
const api = @import("api.zig");

// Process-wide, as the handler list is. `installs` counts platforms, so the
// second one shares what the first installed.
var installs: u32 = 0;
var wake: ?api.HANDLE = null;
var requested: std.atomic.Value(bool) = .init(false);

pub const InstallError = error{TerminationHandlerFailed};

pub fn install() InstallError!void {
    if (installs != 0) {
        installs += 1;
        return;
    }
    // Auto-reset: one wait consumes the wake and the flag keeps the answer. A
    // manual-reset event would end every later wait at once.
    const created = api.CreateEventW(null, .FALSE, .FALSE, null) orelse return error.TerminationHandlerFailed;
    errdefer std.os.windows.CloseHandle(created);
    requested.store(false, .release);
    wake = created;
    errdefer wake = null;
    if (!api.SetConsoleCtrlHandler(handle, .TRUE).toBool()) return error.TerminationHandlerFailed;
    installs = 1;
}

pub fn uninstall() void {
    std.debug.assert(installs != 0);
    installs -= 1;
    if (installs != 0) return;
    _ = api.SetConsoleCtrlHandler(handle, .FALSE);
    std.os.windows.CloseHandle(wake.?);
    wake = null;
}

// What the wait watches. Valid between `install` and `uninstall`.
pub fn event() api.HANDLE {
    return wake.?;
}

pub fn requestedClose() bool {
    return requested.load(.acquire);
}

fn handle(control: api.DWORD) callconv(.winapi) api.BOOL {
    const interrupt = switch (control) {
        api.CTRL_C_EVENT, api.CTRL_BREAK_EVENT => true,
        api.CTRL_CLOSE_EVENT, api.CTRL_LOGOFF_EVENT, api.CTRL_SHUTDOWN_EVENT => false,
        else => return .FALSE,
    };
    if (requested.swap(true, .acq_rel) and interrupt) return .FALSE;
    if (wake) |handle_| _ = api.SetEvent(handle_);
    if (!interrupt) api.Sleep(api.INFINITE);
    return .TRUE;
}

// The handler is called directly: a control event generated for real goes to
// every process attached to the console, the build that runs this included.
test "an interrupt asks to close and wakes the wait, a second one is passed on" {
    try install();
    defer uninstall();
    try std.testing.expect(!requestedClose());

    try std.testing.expect(handle(api.CTRL_C_EVENT).toBool());
    try std.testing.expect(requestedClose());
    try std.testing.expectEqual(api.WAIT_OBJECT_0, api.WaitForSingleObject(event(), 0));

    try std.testing.expect(!handle(api.CTRL_BREAK_EVENT).toBool());
}

const events = @import("events.zig");
const window = @import("window.zig");
const input = @import("input.zig");

pub const Extent2D = @import("types.zig").Extent2D;
pub const Clock = @import("clock.zig").Clock;

// SPA POD, the format PipeWire's messages and parameters are written in: the
// audio backend's stream format, and a native-protocol client's messages.
pub const spa_pod = @import("spa_pod.zig");

pub const SystemFont = @import("system_font.zig").Found;
pub const SystemFontError = @import("system_font.zig").Error;
pub const SystemFontHintStyle = @import("system_font.zig").HintStyle;
pub const SystemFontRendering = @import("system_font.zig").Rendering;
pub const SystemFontRequest = @import("system_font.zig").Request;
pub const SystemFontSubpixel = @import("system_font.zig").SubpixelLayout;
pub const SystemFontWeight = @import("system_font.zig").Weight;
pub const findSystemFont = @import("system_font.zig").find;

pub const Platform = window.Platform;
pub const Window = window.Window;
pub const NativeHandles = window.NativeHandles;
pub const NativeDisplay = window.NativeDisplay;
pub const WindowOptions = window.WindowOptions;
pub const Layer = window.Layer;
pub const Edges = window.Edges;
pub const Margins = window.Margins;
pub const ExclusiveZone = window.ExclusiveZone;
pub const KeyboardFocus = window.KeyboardFocus;
pub const LogicalRect = window.LogicalRect;
pub const Aspect = window.Aspect;
pub const fitAspect = window.fitAspect;
pub const fitRequest = window.fitRequest;
pub const InputRegion = window.InputRegion;
pub const LayerOptions = window.LayerOptions;
pub const Placement = window.Placement;
pub const PopupAdjustment = window.PopupAdjustment;
pub const PopupOptions = window.PopupOptions;
pub const Output = window.Output;
pub const OutputId = window.OutputId;
pub const max_outputs = window.max_outputs;
pub const max_output_name = window.max_output_name;
pub const SessionLock = window.SessionLock;
pub const WaitSource = window.WaitSource;
pub const WaitSlot = window.WaitSlot;
pub const waitSlots = window.waitSlots;
pub const CursorMode = window.CursorMode;
pub const InitError = window.InitError;
pub const CreateWindowError = window.CreateWindowError;
pub const CreateLayerSurfaceError = window.CreateLayerSurfaceError;
pub const CreatePopupError = window.CreatePopupError;
pub const SessionLockError = window.SessionLockError;
pub const UnlockSessionError = window.UnlockSessionError;
pub const CreateLockSurfaceError = window.CreateLockSurfaceError;
pub const CursorModeError = window.CursorModeError;
pub const InputRegionError = window.InputRegionError;
pub const ClipboardError = window.ClipboardError;
pub const ShowPixelsError = window.ShowPixelsError;
pub const validatePixels = window.validatePixels;

pub const Input = input.Input;
pub const InputState = @import("input_state.zig").InputState;
pub const framebufferPosition = @import("input_state.zig").framebufferPosition;
pub const EventQueue = @import("event_queue.zig").EventQueue;
pub const initial_event_capacity = input.initial_event_capacity;
pub const max_event_capacity = input.max_event_capacity;

pub const DeviceId = events.DeviceId;
pub const PhysicalKey = events.PhysicalKey;
pub const NamedKey = events.NamedKey;
pub const KeyAction = events.KeyAction;
pub const Modifiers = events.Modifiers;
pub const KeyEvent = events.KeyEvent;
pub const TextKind = events.TextKind;
pub const TextChunk = events.TextChunk;
pub const CursorEvent = events.CursorEvent;
pub const CursorLeaveEvent = events.CursorLeaveEvent;
pub const MouseButton = events.MouseButton;
pub const MouseButtonEvent = events.MouseButtonEvent;
pub const ScrollPhase = events.ScrollPhase;
pub const ScrollSource = events.ScrollSource;
pub const ScrollEvent = events.ScrollEvent;
pub const PinchPhase = events.PinchPhase;
pub const PinchEvent = events.PinchEvent;
pub const FocusEvent = events.FocusEvent;
pub const SurfaceMetrics = events.SurfaceMetrics;
pub const Payload = events.Payload;
pub const Event = events.Event;

// The Wayland transport itself, for an application that speaks a protocol this
// module has no contract for, such as the compositor's workspaces. What the
// display is cast from is `NativeDisplay.wayland`, and a second registry on it
// is the application's own. Its events are dispatched by
// `Platform`'s pump along with everything else, and its proxies are destroyed
// before the platform is.
//
// Empty elsewhere, so naming it on another target fails to compile where it is
// used.
pub const wayland = if (@import("builtin").target.os.tag == .linux) struct {
    pub const client = @import("backend/linux/wl/client.zig");
    pub const core = @import("backend/linux/wl/protocol/wayland.zig");
    pub const ext_workspace = @import("backend/linux/wl/protocol/ext_workspace_v1.zig");
    pub const ext_data_control = @import("backend/linux/wl/protocol/ext_data_control_v1.zig");
} else struct {};

pub const AudioOutput = @import("audio.zig").Output;
pub const AudioFormat = @import("audio.zig").Format;
pub const AudioChannel = @import("audio.zig").Channel;
pub const AudioOptions = @import("audio.zig").Options;
pub const AudioRender = @import("audio.zig").Render;
pub const AudioTiming = @import("audio.zig").Timing;
pub const AudioState = @import("audio.zig").State;
pub const AudioError = @import("audio.zig").Error;
pub const AudioActiveError = @import("audio.zig").ActiveError;
pub const AudioProcessFailure = @import("audio.zig").ProcessFailure;

test {
    if (comptime @import("builtin").target.os.tag == .linux) {
        _ = @import("backend/linux/pw/format.zig");
        _ = @import("backend/linux/pw/client.zig");
        _ = @import("backend/linux/PipeWire.zig");
    }
    if (comptime @import("builtin").target.os.tag == .windows) {
        _ = @import("backend/windows/win32/termination.zig");
        _ = @import("backend/windows/Wasapi.zig");
    }
}

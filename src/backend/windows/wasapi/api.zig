const windows = @import("std").os.windows;

// The part of COM, the device enumerator and WASAPI the audio backend calls.
//
// Transcribed from the MinGW-w64 headers that ship with Zig
// (`lib/libc/include/any-windows-any`: mmdeviceapi.h, audioclient.h,
// audiosessiontypes.h, mmreg.h, ksmedia.h, avrt.h). A vtable lists every method
// up to the last one called, in declaration order; the ones nothing calls are
// untyped slots, because a signature nothing calls is a signature nothing has
// checked.

pub const HRESULT = i32;
pub const GUID = windows.GUID;
pub const HANDLE = windows.HANDLE;
pub const DWORD = windows.DWORD;
pub const BOOL = windows.BOOL;

const Slot = *const anyopaque;

// audioclient.h: MAKE_HRESULT with the facility 0x889.
pub const AUDCLNT_E_DEVICE_INVALIDATED: HRESULT = @bitCast(@as(u32, 0x88890004));
pub const AUDCLNT_E_SERVICE_NOT_RUNNING: HRESULT = @bitCast(@as(u32, 0x88890010));
pub const AUDCLNT_E_RESOURCES_INVALIDATED: HRESULT = @bitCast(@as(u32, 0x88890026));

pub const STREAMFLAGS_EVENTCALLBACK: DWORD = 0x00040000;
pub const STREAMFLAGS_SRC_DEFAULT_QUALITY: DWORD = 0x08000000;
pub const STREAMFLAGS_AUTOCONVERTPCM: DWORD = 0x80000000;
pub const BUFFERFLAGS_SILENT: DWORD = 0x2;
pub const SHAREMODE_SHARED: c_int = 0;
pub const data_flow_render: c_int = 0;
pub const role_console: c_int = 0;
pub const CLSCTX_ALL: DWORD = 0x17;
pub const COINIT_MULTITHREADED: DWORD = 0;

pub const CLSID_MMDeviceEnumerator = GUID.parse("{bcde0395-e52f-467c-8e3d-c4579291692e}");
pub const IID_IMMDeviceEnumerator = GUID.parse("{a95664d2-9614-4f35-a746-de8db63617e6}");
pub const IID_IAudioClient = GUID.parse("{1cb9ad4c-dbfa-4c32-b178-c2f568a703b2}");
pub const IID_IAudioRenderClient = GUID.parse("{f294acfc-3146-4483-a7bf-addca7c260e2}");
pub const IID_IAudioClock = GUID.parse("{cd63314f-3fba-4a1b-812c-ef96358728e7}");
pub const SUBTYPE_IEEE_FLOAT = GUID.parse("{00000003-0000-0010-8000-00aa00389b71}");

// ksmedia.h
pub const SPEAKER_FRONT_LEFT: DWORD = 0x1;
pub const SPEAKER_FRONT_RIGHT: DWORD = 0x2;
pub const SPEAKER_FRONT_CENTER: DWORD = 0x4;
pub const SPEAKER_LOW_FREQUENCY: DWORD = 0x8;
pub const SPEAKER_BACK_LEFT: DWORD = 0x10;
pub const SPEAKER_BACK_RIGHT: DWORD = 0x20;
pub const SPEAKER_SIDE_LEFT: DWORD = 0x200;
pub const SPEAKER_SIDE_RIGHT: DWORD = 0x400;

// mmreg.h declares these under one-byte packing. Every field lands on its
// natural alignment anyway, which the size below holds it to.
pub const WAVEFORMATEXTENSIBLE = extern struct {
    format_tag: u16 = 0xfffe,
    channels: u16,
    samples_per_second: u32,
    bytes_per_second: u32,
    block_align: u16,
    bits_per_sample: u16,
    extra_size: u16 = 22,
    valid_bits_per_sample: u16,
    channel_mask: DWORD,
    sub_format: GUID,

    comptime {
        if (@sizeOf(WAVEFORMATEXTENSIBLE) != 40) @compileError("WAVEFORMATEXTENSIBLE is 40 bytes");
    }
};

pub const IMMDeviceEnumerator = extern struct {
    vtable: *const extern struct {
        QueryInterface: Slot,
        AddRef: Slot,
        Release: *const fn (*IMMDeviceEnumerator) callconv(.winapi) u32,
        EnumAudioEndpoints: Slot,
        GetDefaultAudioEndpoint: *const fn (*IMMDeviceEnumerator, flow: c_int, role: c_int, device: *?*IMMDevice) callconv(.winapi) HRESULT,
    },
};

pub const IMMDevice = extern struct {
    vtable: *const extern struct {
        QueryInterface: Slot,
        AddRef: Slot,
        Release: *const fn (*IMMDevice) callconv(.winapi) u32,
        Activate: *const fn (*IMMDevice, iid: *const GUID, context: DWORD, parameters: ?*anyopaque, object: *?*anyopaque) callconv(.winapi) HRESULT,
    },
};

pub const IAudioClient = extern struct {
    vtable: *const extern struct {
        QueryInterface: Slot,
        AddRef: Slot,
        Release: *const fn (*IAudioClient) callconv(.winapi) u32,
        Initialize: *const fn (*IAudioClient, share_mode: c_int, flags: DWORD, buffer_duration: i64, periodicity: i64, format: *const WAVEFORMATEXTENSIBLE, session: ?*const GUID) callconv(.winapi) HRESULT,
        GetBufferSize: *const fn (*IAudioClient, frames: *u32) callconv(.winapi) HRESULT,
        GetStreamLatency: *const fn (*IAudioClient, latency_100ns: *i64) callconv(.winapi) HRESULT,
        GetCurrentPadding: *const fn (*IAudioClient, frames: *u32) callconv(.winapi) HRESULT,
        IsFormatSupported: Slot,
        GetMixFormat: Slot,
        GetDevicePeriod: Slot,
        Start: *const fn (*IAudioClient) callconv(.winapi) HRESULT,
        Stop: *const fn (*IAudioClient) callconv(.winapi) HRESULT,
        Reset: *const fn (*IAudioClient) callconv(.winapi) HRESULT,
        SetEventHandle: *const fn (*IAudioClient, event: HANDLE) callconv(.winapi) HRESULT,
        GetService: *const fn (*IAudioClient, iid: *const GUID, service: *?*anyopaque) callconv(.winapi) HRESULT,
    },
};

pub const IAudioRenderClient = extern struct {
    vtable: *const extern struct {
        QueryInterface: Slot,
        AddRef: Slot,
        Release: *const fn (*IAudioRenderClient) callconv(.winapi) u32,
        GetBuffer: *const fn (*IAudioRenderClient, frames: u32, data: *?[*]u8) callconv(.winapi) HRESULT,
        ReleaseBuffer: *const fn (*IAudioRenderClient, frames: u32, flags: DWORD) callconv(.winapi) HRESULT,
    },
};

pub const IAudioClock = extern struct {
    vtable: *const extern struct {
        QueryInterface: Slot,
        AddRef: Slot,
        Release: *const fn (*IAudioClock) callconv(.winapi) u32,
        GetFrequency: *const fn (*IAudioClock, frequency: *u64) callconv(.winapi) HRESULT,
        // `qpc` is the performance counter at the reading, in 100 ns units.
        GetPosition: *const fn (*IAudioClock, position: *u64, qpc: ?*u64) callconv(.winapi) HRESULT,
    },
};

pub extern "ole32" fn CoInitializeEx(reserved: ?*anyopaque, model: DWORD) callconv(.winapi) HRESULT;
pub extern "ole32" fn CoUninitialize() callconv(.winapi) void;
pub extern "ole32" fn CoCreateInstance(class: *const GUID, outer: ?*anyopaque, context: DWORD, iid: *const GUID, object: *?*anyopaque) callconv(.winapi) HRESULT;

pub extern "avrt" fn AvSetMmThreadCharacteristicsW(task: [*:0]const u16, index: *DWORD) callconv(.winapi) ?HANDLE;
pub extern "avrt" fn AvRevertMmThreadCharacteristics(task: HANDLE) callconv(.winapi) BOOL;

pub const WAIT_TIMEOUT: DWORD = 0x102;
pub extern "kernel32" fn WaitForMultipleObjects(count: DWORD, handles: [*]const HANDLE, wait_all: BOOL, milliseconds: DWORD) callconv(.winapi) DWORD;

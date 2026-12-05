pub const CursorPolicy = @import("cursor.zig").CursorPolicy;
comptime {
    _ = @import("cursor.zig");
}

pub const Host = opaque {};

pub const HostStyle = extern struct {
    is_dark: bool,
    accent_r: f32,
    accent_g: f32,
    accent_b: f32,
    accent_a: f32,
    text_scale: f32,
};

pub const EventKind = enum(i32) {
    key_down = 1,
    key_up = 2,
    mouse_move = 3,
    mouse_down = 4,
    mouse_up = 5,
    scroll = 6,
    pointer_leave = 7,
    menu_toggle = 8,
    fullscreen_changed = 9,
    rel_mouse_move = 10,
    pointer_lock_changed = 11,
    _,
};

pub const Mod = struct {
    pub const shift: u32 = 1 << 0;
    pub const ctrl: u32 = 1 << 1;
    pub const alt: u32 = 1 << 2;
    pub const super: u32 = 1 << 3;
};

pub const Key = enum(i32) {
    unknown = 0,
    escape = 1,
    tab = 2,
    enter = 3,
    space = 4,
    backspace = 5,
    left = 6,
    right = 7,
    up = 8,
    down = 9,
    home = 10,
    end = 11,
    f1 = 12,
    f2 = 13,
    f3 = 14,
    f4 = 15,
    f11 = 16,
    f12 = 17,
    comma = 18,
    period = 19,
    slash = 20,
    minus = 21,
    equal = 22,
    k0 = 30,
    k1 = 31,
    k2 = 32,
    k3 = 33,
    k4 = 34,
    k5 = 35,
    k6 = 36,
    k7 = 37,
    k8 = 38,
    k9 = 39,
    a = 65,
    b = 66,
    c = 67,
    d = 68,
    e = 69,
    f = 70,
    g = 71,
    h = 72,
    i = 73,
    j = 74,
    k = 75,
    l = 76,
    m = 77,
    n = 78,
    o = 79,
    p = 80,
    q = 81,
    r = 82,
    s = 83,
    t = 84,
    u = 85,
    v = 86,
    w = 87,
    x = 88,
    y = 89,
    z = 90,
    _,
};

pub const Event = extern struct {
    kind: i32,
    key: i32,
    mods: u32,
    unicode: u32,
    x: f64,
    y: f64,

    pub fn getKind(self: Event) EventKind {
        return @fromBackingInt(self.kind);
    }

    pub fn getKey(self: Event) Key {
        return @fromBackingInt(self.key);
    }
};

pub const FrameInfo = extern struct {
    gl_fbo: u32,
    fb_width: i32,
    fb_height: i32,
    logical_width: f32,
    logical_height: f32,
    dpi_scale: f32,
    frame_time_sec: f64,
};

pub const Callbacks = extern struct {
    user_data: ?*anyopaque = null,
    on_realize: ?*const fn (?*anyopaque) callconv(.c) void = null,
    on_unrealize: ?*const fn (?*anyopaque) callconv(.c) void = null,
    on_render: ?*const fn (?*anyopaque, *const FrameInfo) callconv(.c) void = null,
    on_event: ?*const fn (?*anyopaque, *const Event) callconv(.c) void = null,
    on_open_file: ?*const fn (?*anyopaque, [*:0]const u8) callconv(.c) void = null,
    on_style_changed: ?*const fn (?*anyopaque, *const HostStyle) callconv(.c) void = null,
};

pub extern fn df_host_run(argc: c_int, argv: [*c][*c]u8, cbs: *const Callbacks, out_host_ptr: *?*Host) c_int;
pub extern fn df_host_set_title(host: ?*Host, title: [*:0]const u8, subtitle: [*:0]const u8) void;
pub extern fn df_host_set_menu_active(host: ?*Host, active: bool) void;
pub extern fn df_host_toggle_fullscreen(host: ?*Host) void;
pub extern fn df_host_set_fullscreen(host: ?*Host, fullscreen: bool) void;
pub extern fn df_host_is_fullscreen(host: ?*Host) bool;
pub extern fn df_host_open_file_dialog(host: ?*Host) void;
pub extern fn df_host_set_cursor_hidden(host: ?*Host, hidden: bool) void;
pub extern fn df_host_is_cursor_force_visible(host: ?*Host) bool;
pub extern fn df_host_set_pointer_lock(host: ?*Host, locked: bool) bool;
pub extern fn df_host_is_pointer_locked(host: ?*Host) bool;
pub extern fn df_host_quit(host: ?*Host) void;
pub extern fn df_host_get_style(host: ?*Host, out_style: *HostStyle) void;
pub extern fn df_host_set_frame_cap_sec(host: ?*Host, min_interval_sec: f64) void;
pub extern fn df_host_make_current(host: ?*Host) bool;
pub extern fn df_host_queue_render(host: ?*Host) void;

pub const GamepadState = extern struct {
    connected: bool = false,
    lx: f32 = 0,
    ly: f32 = 0,
    rx: f32 = 0,
    ry: f32 = 0,
    lt: f32 = 0,
    rt: f32 = 0,
    buttons: u32 = 0,
    buttons_pressed: u32 = 0,
};

pub const GamepadBtn = struct {
    pub const a: u32 = 1 << 0;
    pub const b: u32 = 1 << 1;
    pub const x: u32 = 1 << 2;
    pub const y: u32 = 1 << 3;
    pub const lb: u32 = 1 << 4;
    pub const rb: u32 = 1 << 5;
    pub const start: u32 = 1 << 6;
    pub const select: u32 = 1 << 7;
    pub const up: u32 = 1 << 8;
    pub const down: u32 = 1 << 9;
    pub const left: u32 = 1 << 10;
    pub const right: u32 = 1 << 11;
};

pub extern fn df_gamepad_init() void;
pub extern fn df_gamepad_shutdown() void;
pub extern fn df_gamepad_poll(out: *GamepadState) void;

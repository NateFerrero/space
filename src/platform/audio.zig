const builtin = @import("builtin");

extern fn df_audio_init() void;
extern fn df_audio_shutdown() void;
extern fn df_audio_set_volume(vol_0_to_1: f32) void;
extern fn df_audio_beep(freq_hz: f32, duration_ms: c_int, waveform: c_int) void;
extern fn df_audio_set_thrusters(main_level: f32, rcs_level: f32) void;
extern fn df_audio_rcs_valve_pop(strength: f32) void;

pub fn init() void {
    if (builtin.is_test) return;
    df_audio_init();
}

pub fn shutdown() void {
    if (builtin.is_test) return;
    df_audio_shutdown();
}

pub fn setVolume(vol_0_to_1: f32) void {
    if (builtin.is_test) return;
    df_audio_set_volume(vol_0_to_1);
}

pub fn beep(freq_hz: f32, duration_ms: i32, waveform: i32) void {
    if (builtin.is_test) return;
    df_audio_beep(freq_hz, @intCast(duration_ms), @intCast(waveform));
}

pub fn setThrusters(main_level: f32, rcs_level: f32) void {
    if (builtin.is_test) return;
    df_audio_set_thrusters(main_level, rcs_level);
}

pub fn rcsValvePop(strength: f32) void {
    if (builtin.is_test) return;
    df_audio_rcs_valve_pop(strength);
}

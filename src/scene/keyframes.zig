const std = @import("std");
const math = std.math;
const m = @import("../math.zig");

pub const Ease = enum {
    linear,
    in_quad,
    out_quad,
    in_out_quad,
    in_cubic,
    out_cubic,
    in_out_cubic,
    in_out_expo,
    smoothstep,
};

pub fn applyEase(ease: Ease, u_in: f32) f32 {
    const u = m.clamp(u_in, 0.0, 1.0);
    return switch (ease) {
        .linear => u,
        .in_quad => u * u,
        .out_quad => 1.0 - (1.0 - u) * (1.0 - u),
        .in_out_quad => if (u < 0.5) 2.0 * u * u else 1.0 - 2.0 * (1.0 - u) * (1.0 - u),
        .in_cubic => u * u * u,
        .out_cubic => blk: {
            const r = 1.0 - u;
            break :blk 1.0 - r * r * r;
        },
        .in_out_cubic => if (u < 0.5) 4.0 * u * u * u else blk: {
            const r = -2.0 * u + 2.0;
            break :blk 1.0 - (r * r * r) * 0.5;
        },
        .in_out_expo => if (u <= 0.0) 0.0 else if (u >= 1.0) 1.0 else if (u < 0.5)
            0.5 * math.pow(f32, 2.0, 20.0 * u - 10.0)
        else
            1.0 - 0.5 * math.pow(f32, 2.0, -20.0 * u + 10.0),
        .smoothstep => u * u * (3.0 - 2.0 * u),
    };
}

pub const LoopMode = enum {
    clamp,
    loop,
    ping_pong,
};

pub const ScalarKey = struct {
    time: f32,
    value: f32,
    ease: Ease = .linear,
};

pub const Vec3Key = struct {
    time: f32,
    value: m.Vec3,
    ease: Ease = .linear,
};

pub const ScalarTrack = struct {
    keys: []const ScalarKey,
    loop: LoopMode = .loop,

    pub fn eval(self: ScalarTrack, t_in: f32) f32 {
        if (self.keys.len == 0) return 0;
        if (self.keys.len == 1) return self.keys[0].value;
        const t = wrapTime(t_in, self.keys[0].time, self.keys[self.keys.len - 1].time, self.loop);
        if (t <= self.keys[0].time) return self.keys[0].value;
        for (0..self.keys.len - 1) |i| {
            const a = self.keys[i];
            const b = self.keys[i + 1];
            if (t <= b.time) {
                const span = b.time - a.time;
                const u = if (span > 1e-6) (t - a.time) / span else 1.0;
                return m.lerp(a.value, b.value, applyEase(b.ease, u));
            }
        }
        return self.keys[self.keys.len - 1].value;
    }
};

pub const Vec3Track = struct {
    keys: []const Vec3Key,
    loop: LoopMode = .loop,

    pub fn eval(self: Vec3Track, t_in: f32) m.Vec3 {
        if (self.keys.len == 0) return m.Vec3.zero;
        if (self.keys.len == 1) return self.keys[0].value;
        const t = wrapTime(t_in, self.keys[0].time, self.keys[self.keys.len - 1].time, self.loop);
        if (t <= self.keys[0].time) return self.keys[0].value;
        for (0..self.keys.len - 1) |i| {
            const a = self.keys[i];
            const b = self.keys[i + 1];
            if (t <= b.time) {
                const span = b.time - a.time;
                const u = if (span > 1e-6) (t - a.time) / span else 1.0;
                return m.Vec3.lerp(a.value, b.value, applyEase(b.ease, u));
            }
        }
        return self.keys[self.keys.len - 1].value;
    }
};

fn wrapTime(t: f32, start: f32, end: f32, mode: LoopMode) f32 {
    const dur = end - start;
    if (dur <= 1e-6) return start;
    return switch (mode) {
        .clamp => m.clamp(t, start, end),
        .loop => start + @mod(t - start, dur),
        .ping_pong => blk: {
            const period = dur * 2.0;
            const phase = @mod(t - start, period);
            break :blk if (phase <= dur) start + phase else start + (period - phase);
        },
    };
}

test "keyframe track interpolation" {
    const keys = [_]ScalarKey{
        .{ .time = 0, .value = 0 },
        .{ .time = 2, .value = 10, .ease = .linear },
        .{ .time = 4, .value = 0, .ease = .in_out_cubic },
    };
    const track = ScalarTrack{ .keys = &keys, .loop = .loop };
    try std.testing.expectApproxEqAbs(@as(f32, 5.0), track.eval(1.0), 1e-4);
    try std.testing.expectApproxEqAbs(@as(f32, 5.0), track.eval(5.0), 1e-4);
}

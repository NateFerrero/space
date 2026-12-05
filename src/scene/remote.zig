//! Distant LOD remotes: auto-loaded non-walkable scenes stitched into a host
//! (e.g. Quincy's Trading Post far LOD outside DEEP-89 windows).

const std = @import("std");
const Allocator = std.mem.Allocator;
const m = @import("../math.zig");
const model = @import("model.zig");
const state_mod = @import("state.zig");
const addon = @import("addon.zig");

pub const ORBIT_PERIOD_H: f32 = 10.7;

/// Publish shared orbit clock + per-remote sky offsets for expression-driven mounts.
pub fn publishOrbit(
    state: *state_mod.StateStore,
    world_time_h: f32,
    remotes: []const model.RemoteDef,
    planet_dir: m.Vec3,
) void {
    const phase = fract(world_time_h / ORBIT_PERIOD_H);
    state.setRuntime("orbit_phase", phase, true) catch {};
    state.setRuntime("orbit_period_h", ORBIT_PERIOD_H, true) catch {};

    const pd = if (planet_dir.lenSq() > 1e-6) planet_dir.normalize() else m.Vec3.init(0, 0.2, -1).normalize();
    // Basis for orbital plane roughly perpendicular to planet_dir.
    const up = m.Vec3.up;
    var right = pd.cross(up);
    if (right.lenSq() < 1e-6) right = m.Vec3.init(1, 0, 0);
    right = right.normalize();
    const bitangent = right.cross(pd).normalize();

    for (remotes) |rem| {
        if (rem.anchor != .planet) continue;
        const ang = phase * std.math.tau;
        const c = @cos(ang);
        const s = @sin(ang);
        const radial = pd.scale(rem.orbit_radius_scale).add(right.scale(c * rem.orbit_radius_scale * 0.35)).add(bitangent.scale(s * rem.orbit_radius_scale * 0.35));
        const elev = up.scale(rem.orbit_elevation);
        const p = radial.add(elev).scale(48.0); // metres outside windows
        publishVec(state, rem.name, "_ox", p.x);
        publishVec(state, rem.name, "_oy", p.y);
        publishVec(state, rem.name, "_oz", p.z);
    }
}

fn publishVec(state: *state_mod.StateStore, name: []const u8, comptime suffix: []const u8, v: f32) void {
    var buf: [96]u8 = undefined;
    const key = std.fmt.bufPrint(&buf, "{s}" ++ suffix, .{name}) catch return;
    state.setRuntime(key, v, true) catch {};
}

fn fract(x: f32) f32 {
    return x - @floor(x);
}

/// Convert scene remotes into temporary AddonLinks (no approach) and auto-summon them.
pub fn registerAndAutoSummon(
    links: *addon.LinkSet,
    remotes: []const model.RemoteDef,
    state: *state_mod.StateStore,
) void {
    // Remotes are already registered via LinkSet.reset when the host lists them as
    // synthesized addons — see App.seedRemotesAsAddons. Here we only auto-summon.
    for (remotes) |rem| {
        if (!rem.auto) continue;
        _ = links.summon(rem.name, state);
    }
}

/// Build AddonLink descriptors from remotes (caller owns nothing; strings borrow from scene arena).
pub fn asAddonLinks(gpa: Allocator, remotes: []const model.RemoteDef) Allocator.Error![]model.AddonLink {
    const out = try gpa.alloc(model.AddonLink, remotes.len);
    for (remotes, 0..) |rem, i| {
        out[i] = .{
            .name = rem.name,
            .label = if (rem.label.len > 0) rem.label else rem.name,
            .scene = rem.scene,
            .pos = rem.pos,
            .rot = rem.rot,
            .min_load_sec = rem.min_load_sec,
        };
    }
    return out;
}

test "orbit phase wraps" {
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), fract(0.0), 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), fract(10.7 * 0.5 / 10.7), 1e-4);
}

//! Quincy's Trading Post emergency fuel delivery drone cutscene controller.
//!
//! Coordinates the 3D refueling drone's approach, umbilical hose coupling, glowing deuterium
//! transfer pulses, smooth live `skiff_fuel` gauge climb, cockpit dial close-up, and departure
//! relative to wherever the player's skiff is landed on Quincy.

const std = @import("std");
const m = @import("math.zig");
const cam_mod = @import("camera.zig");
const CameraBasis = cam_mod.CameraBasis;

pub const TOTAL_DURATION: f32 = 10.5;
pub const APPROACH_END: f32 = 2.8;
pub const CONNECT_END: f32 = 4.8;
pub const FLOW_EXTERIOR_END: f32 = 5.8;
pub const FLOW_COCKPIT_END: f32 = 8.8;
pub const FUEL_RAMP_START: f32 = 5.0;
pub const FUEL_RAMP_END: f32 = 8.5;
pub const SKIP_UNLOCK_TIME: f32 = 0.6;

/// Skiff-local coordinates of the port-side external fuel intake flange (in `skiff_cockpit.dfs`).
pub const SKIFF_PORT_LOCAL = m.Vec3.init(-0.52, 0.80, -1.08);
/// Skiff-local hover dock point for the drone's center while coupling & pumping.
/// Delta to `SKIFF_PORT_LOCAL` is `(+1.40, -0.70, 0.0)`, matching `fuel_drone.dfs` boom geometry.
pub const DRONE_DOCK_LOCAL = m.Vec3.init(-1.92, 1.50, -1.08);
const DRONE_START_LOCAL = m.Vec3.init(-17.0, 13.5, -15.0);
const DRONE_APPROACH_CTRL = m.Vec3.init(-6.2, 4.4, -3.5);
const DRONE_DEPART_CTRL = m.Vec3.init(-4.6, 5.4, -6.5);
const DRONE_DEPART_END = m.Vec3.init(-12.0, 14.2, -18.0);

pub const Phase = enum(u8) {
    approach = 0,
    connect = 1,
    flow_exterior = 2,
    flow_cockpit = 3,
    depart = 4,
};

pub const StepEvents = struct {
    finished: bool = false,
    clamp_locked: bool = false,
    flow_started: bool = false,
    pump_tick: bool = false,
    transfer_complete: bool = false,
    detached: bool = false,
};

pub const AnimParams = struct {
    thruster: f32 = 0.75,
    hose_ext: f32 = 0.0,
    clamp_lock: f32 = 0.0,
    flow: f32 = 0.0,
    flow_phase: f32 = 0.0,
    tank_level: f32 = 0.90,
    done: f32 = 0.0,
    cockpit_shot: bool = false,
    phase: Phase = .approach,
    banner_title: []const u8 = "QTP EMERGENCY FUEL DRONE // D-09",
    banner_subtitle: []const u8 = "Approaching your landing site...",
};

pub const FuelDroneCutscene = struct {
    active: bool = false,
    elapsed: f32 = 0.0,
    start_fuel: f32 = 0.0,
    target_fuel: f32 = 0.35,
    current_fuel: f32 = 0.0,
    cost: f32 = 45.0,
    skiff_mount: m.Mat4 = m.Mat4.identity,
    was_boarded: bool = false,
    clamp_audio_played: bool = false,
    flow_audio_played: bool = false,
    complete_audio_played: bool = false,
    detach_audio_played: bool = false,
    next_pump_tick_t: f32 = 5.15,

    pub fn start(
        self: *FuelDroneCutscene,
        skiff_mount: m.Mat4,
        start_fuel: f32,
        target_fuel: f32,
        cost: f32,
        was_boarded: bool,
    ) void {
        const sf = m.clamp(start_fuel, 0.0, 1.0);
        const tf = m.clamp(@max(target_fuel, sf), 0.0, 1.0);
        self.* = .{
            .active = true,
            .elapsed = 0.0,
            .start_fuel = sf,
            .target_fuel = tf,
            .current_fuel = sf,
            .cost = cost,
            .skiff_mount = skiff_mount,
            .was_boarded = was_boarded,
            .clamp_audio_played = false,
            .flow_audio_played = false,
            .complete_audio_played = false,
            .detach_audio_played = false,
            .next_pump_tick_t = 5.15,
        };
    }

    pub fn phase(self: *const FuelDroneCutscene) Phase {
        if (self.elapsed < APPROACH_END) return .approach;
        if (self.elapsed < CONNECT_END) return .connect;
        if (self.elapsed < FLOW_EXTERIOR_END) return .flow_exterior;
        if (self.elapsed < FLOW_COCKPIT_END) return .flow_cockpit;
        return .depart;
    }

    pub fn canSkip(self: *const FuelDroneCutscene) bool {
        return self.active and self.elapsed >= SKIP_UNLOCK_TIME;
    }

    /// Immediately finishes the delivery cutscene, snapping fuel to `target_fuel`.
    pub fn skip(self: *FuelDroneCutscene) f32 {
        self.current_fuel = self.target_fuel;
        self.elapsed = TOTAL_DURATION;
        self.active = false;
        return self.target_fuel;
    }

    pub fn step(self: *FuelDroneCutscene, dt: f32) StepEvents {
        if (!self.active) return .{};
        var ev = StepEvents{};
        self.elapsed += @max(dt, 0.0);

        if (self.elapsed >= 4.15 and !self.clamp_audio_played) {
            self.clamp_audio_played = true;
            ev.clamp_locked = true;
        }
        if (self.elapsed >= CONNECT_END and !self.flow_audio_played) {
            self.flow_audio_played = true;
            ev.flow_started = true;
        }

        if (self.elapsed >= FUEL_RAMP_START) {
            const ramp_t = m.smoothstep(FUEL_RAMP_START, FUEL_RAMP_END, self.elapsed);
            self.current_fuel = m.lerp(self.start_fuel, self.target_fuel, ramp_t);
            if (self.elapsed < FUEL_RAMP_END - 0.15 and self.elapsed >= self.next_pump_tick_t) {
                ev.pump_tick = true;
                self.next_pump_tick_t += 0.34;
            }
        } else {
            self.current_fuel = self.start_fuel;
        }

        if (self.elapsed >= FUEL_RAMP_END and !self.complete_audio_played) {
            self.complete_audio_played = true;
            self.current_fuel = self.target_fuel;
            ev.transfer_complete = true;
        }
        if (self.elapsed >= FLOW_COCKPIT_END and !self.detach_audio_played) {
            self.detach_audio_played = true;
            ev.detached = true;
        }
        if (self.elapsed >= TOTAL_DURATION) {
            self.elapsed = TOTAL_DURATION;
            self.current_fuel = self.target_fuel;
            self.active = false;
            ev.finished = true;
        }
        return ev;
    }

    pub fn animParams(self: *const FuelDroneCutscene) AnimParams {
        const t = self.elapsed;
        const ph = self.phase();

        var hose_ext: f32 = 0.0;
        if (t >= 2.90 and t < FLOW_COCKPIT_END) {
            hose_ext = m.smoothstep(2.90, 4.15, t);
        } else if (t >= FLOW_COCKPIT_END) {
            hose_ext = 1.0 - m.smoothstep(8.90, 9.40, t);
        }

        var clamp_lock: f32 = 0.0;
        if (t >= 4.10 and t < FLOW_COCKPIT_END) {
            clamp_lock = m.smoothstep(4.10, 4.32, t);
        } else if (t >= FLOW_COCKPIT_END) {
            clamp_lock = 1.0 - m.smoothstep(8.80, 8.95, t);
        }

        var flow: f32 = 0.0;
        if (t >= CONNECT_END and t < FUEL_RAMP_END) {
            flow = m.smoothstep(CONNECT_END, CONNECT_END + 0.25, t);
        } else if (t >= FUEL_RAMP_END and t < FLOW_COCKPIT_END) {
            flow = 1.0 - m.smoothstep(FUEL_RAMP_END, FLOW_COCKPIT_END - 0.05, t);
        }

        const flow_phase = if (t > CONNECT_END) (t - CONNECT_END) * 1.85 else 0.0;

        var thruster: f32 = 0.78;
        if (t < APPROACH_END) {
            const brake = m.smoothstep(1.2, 2.1, t) * (1.0 - m.smoothstep(2.2, 2.8, t));
            thruster = 0.92 + 0.48 * brake;
        } else if (t >= 9.30) {
            thruster = 0.80 + 0.72 * m.smoothstep(9.30, 9.85, t);
        } else {
            thruster = 0.72 + 0.08 * @sin(t * 7.5);
        }

        const fuel_frac = m.smoothstep(FUEL_RAMP_START, FUEL_RAMP_END, t);
        const delivered = @max(self.target_fuel - self.start_fuel, 0.0);
        const tank_level = m.clamp(0.94 - delivered * 0.52 * fuel_frac, 0.26, 0.96);
        const done: f32 = if (t >= FUEL_RAMP_END) 1.0 else 0.0;

        const subtitle: []const u8 = switch (ph) {
            .approach => "Dispatch confirmed — drone descending to your landing site",
            .connect => if (t >= 4.15)
                "Magnetic coupling locked onto port deuterium intake"
            else
                "Extending umbilical boom to skiff fuel port...",
            .flow_exterior => "Pressurizing transfer line — deuterium flow initiated",
            .flow_cockpit => if (t >= FUEL_RAMP_END)
                "Fuel transfer complete — tank pressurized"
            else
                "Deuterium flowing — monitor cockpit fuel gauge",
            .depart => "Umbilical stowed — QTP Fuel Drone D-09 departing",
        };

        return .{
            .thruster = thruster,
            .hose_ext = hose_ext,
            .clamp_lock = clamp_lock,
            .flow = flow,
            .flow_phase = flow_phase,
            .tank_level = tank_level,
            .done = done,
            .cockpit_shot = (ph == .flow_cockpit),
            .phase = ph,
            .banner_title = "QTP EMERGENCY FUEL DRONE // D-09",
            .banner_subtitle = subtitle,
        };
    }

    fn quadBezier(p0: m.Vec3, p1: m.Vec3, p2: m.Vec3, u: f32) m.Vec3 {
        const inv = 1.0 - u;
        return p0.scale(inv * inv).add(p1.scale(2.0 * inv * u)).add(p2.scale(u * u));
    }

    /// Drone transform in skiff-local space.
    pub fn droneLocalTransform(self: *const FuelDroneCutscene) m.Mat4 {
        const t = self.elapsed;
        var pos = DRONE_DOCK_LOCAL;
        var rot_deg = m.Vec3.zero;

        if (t < APPROACH_END) {
            const u = m.smoothstep(0.0, APPROACH_END, t);
            pos = quadBezier(DRONE_START_LOCAL, DRONE_APPROACH_CTRL, DRONE_DOCK_LOCAL, u);
            const flare = m.smoothstep(0.45, 0.78, u) * (1.0 - m.smoothstep(0.78, 1.0, u));
            const dive = (1.0 - u) * (1.0 - u);
            rot_deg = m.Vec3.init(
                -18.0 * dive + 14.0 * flare,
                -28.0 * dive,
                -16.0 * (1.0 - u) + 10.0 * flare,
            );
        } else if (t < 9.30) {
            const ap = self.animParams();
            const free_hover = 1.0 - ap.clamp_lock;
            pos = DRONE_DOCK_LOCAL.add(m.Vec3.init(
                0.0,
                free_hover * 0.018 * @sin(t * 3.8),
                0.0,
            ));
            rot_deg = m.Vec3.init(
                free_hover * 1.4 * @sin(t * 2.5),
                0.0,
                free_hover * 1.2 * @cos(t * 2.1),
            );
        } else {
            const u = m.smoothstep(9.30, TOTAL_DURATION, t);
            pos = quadBezier(DRONE_DOCK_LOCAL, DRONE_DEPART_CTRL, DRONE_DEPART_END, u);
            rot_deg = m.Vec3.init(
                -20.0 * u,
                -22.0 * u,
                14.0 * u,
            );
        }

        return m.Mat4.fromTRS(pos, rot_deg, m.Vec3.one);
    }

    pub fn droneWorldMount(self: *const FuelDroneCutscene) m.Mat4 {
        return self.skiff_mount.mul(self.droneLocalTransform());
    }

    /// World-space reference position (skiff ground center) for city tile streaming during cutscene.
    pub fn anchorWorldPos(self: *const FuelDroneCutscene) m.Vec3 {
        return self.skiff_mount.transformPoint(m.Vec3.init(0.0, 1.3, 0.0));
    }

    /// Cinematic world-space camera basis for the current timestamp.
    pub fn cameraBasis(self: *const FuelDroneCutscene, far_plane: f32) CameraBasis {
        const t = self.elapsed;
        var eye_local = m.Vec3.zero;
        var tgt_local = m.Vec3.zero;
        var fov_deg: f32 = 54.0;

        if (t < APPROACH_END) {
            const u = m.smoothstep(0.0, APPROACH_END, t);
            eye_local = m.Vec3.init(-5.2, 2.75, -5.2).lerp(m.Vec3.init(-3.55, 2.02, -4.05), u);
            const dpos = self.droneLocalTransform().cols[3].xyz();
            const track_blend = m.smoothstep(0.15, 0.92, u);
            const sky_focus = dpos.lerp(m.Vec3.init(-0.9, 1.0, -1.0), 0.35);
            tgt_local = sky_focus.lerp(m.Vec3.init(-1.15, 1.15, -1.08), track_blend);
            fov_deg = m.lerp(58.0, 52.0, u);
        } else if (t < CONNECT_END) {
            const u = m.smoothstep(APPROACH_END, CONNECT_END, t);
            eye_local = m.Vec3.init(-3.35, 1.88, -3.85).lerp(m.Vec3.init(-2.68, 1.56, -3.28), u);
            tgt_local = m.Vec3.init(-1.35, 1.26, -1.08).lerp(m.Vec3.init(-1.22, 1.18, -1.08), u);
            fov_deg = m.lerp(54.0, 50.0, u);
        } else if (t < FLOW_EXTERIOR_END) {
            const u = m.smoothstep(CONNECT_END, FLOW_EXTERIOR_END, t);
            eye_local = m.Vec3.init(-2.68, 1.56, -3.28).lerp(m.Vec3.init(-2.48, 1.48, -3.08), u);
            tgt_local = m.Vec3.init(-1.22, 1.18, -1.08).lerp(m.Vec3.init(-1.14, 1.14, -1.08), u);
            fov_deg = 50.0;
        } else if (t < FLOW_COCKPIT_END) {
            // Cockpit close-up framing the glowing FUEL gauge on the left side of the binnacle
            // while keeping the docked drone & glowing hose visible through the port canopy!
            const u = m.smoothstep(FLOW_COCKPIT_END - 3.0, FLOW_COCKPIT_END, t);
            eye_local = m.Vec3.init(0.06, 1.25, -0.34).lerp(m.Vec3.init(-0.02, 1.21, -0.44), u);
            tgt_local = m.Vec3.init(-0.245, 1.055, -0.80).lerp(m.Vec3.init(-0.265, 1.062, -0.81), u);
            fov_deg = m.lerp(50.0, 43.0, u);
        } else {
            const u = m.smoothstep(FLOW_COCKPIT_END, TOTAL_DURATION, t);
            eye_local = m.Vec3.init(-4.15, 2.05, -4.25).lerp(m.Vec3.init(-4.65, 2.35, -4.55), u);
            const dpos = self.droneLocalTransform().cols[3].xyz();
            tgt_local = m.Vec3.init(-0.95, 1.05, -1.05).lerp(dpos.lerp(m.Vec3.init(-1.2, 1.2, -1.0), 0.35), m.smoothstep(0.28, 1.0, u));
            fov_deg = m.lerp(52.0, 58.0, u);
        }

        const world_eye = self.skiff_mount.transformPoint(eye_local);
        const world_tgt = self.skiff_mount.transformPoint(tgt_local);
        const up_hint = self.skiff_mount.transformDir(m.Vec3.up).normalize();
        const fwd = world_tgt.sub(world_eye).normalize();
        const safe_up = if (@abs(fwd.dot(up_hint)) > 0.995) m.Vec3.init(0.0, 0.0, 1.0) else up_hint;
        const right = fwd.cross(safe_up).normalize();
        const up = right.cross(fwd).normalize();

        return .{
            .pos = world_eye,
            .right = right,
            .up = up,
            .fwd = fwd,
            .fov_deg = fov_deg,
            .fov_tan = @tan(std.math.degreesToRadians(fov_deg) * 0.5),
            .near = 0.08,
            .far = @max(far_plane, 600.0),
        };
    }
};

test "fuel drone cutscene progresses approach, coupling, fuel climb, cockpit view, and departure" {
    var cs = FuelDroneCutscene{};
    const mount = m.Mat4.fromTRS(m.Vec3.init(140.0, 0.0, -64.0), m.Vec3.init(0.0, 35.0, 0.0), m.Vec3.one);
    cs.start(mount, 0.0, 0.35, 45.0, true);
    try std.testing.expect(cs.active);
    try std.testing.expectEqual(Phase.approach, cs.phase());
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), cs.current_fuel, 1e-5);

    var saw_lock = false;
    var saw_flow = false;
    var saw_tick = false;
    var saw_complete = false;
    var saw_detach = false;
    var saw_cockpit_shot = false;
    var finished = false;
    var prev_fuel: f32 = 0.0;

    var step_i: usize = 0;
    while (step_i < 240 and !finished) : (step_i += 1) {
        const ev = cs.step(0.05);
        if (ev.clamp_locked) saw_lock = true;
        if (ev.flow_started) saw_flow = true;
        if (ev.pump_tick) saw_tick = true;
        if (ev.transfer_complete) saw_complete = true;
        if (ev.detached) saw_detach = true;
        if (ev.finished) finished = true;

        // Fuel stays at 0 before pumping starts, and increases monotonically once flowing.
        if (cs.elapsed < FUEL_RAMP_START) {
            try std.testing.expectApproxEqAbs(@as(f32, 0.0), cs.current_fuel, 1e-5);
        }
        try std.testing.expect(cs.current_fuel >= prev_fuel - 1e-5);
        prev_fuel = cs.current_fuel;

        const ap = cs.animParams();
        if (ap.cockpit_shot) saw_cockpit_shot = true;

        const cam = cs.cameraBasis(6000.0);
        try std.testing.expectApproxEqAbs(@as(f32, 1.0), cam.fwd.len(), 1e-3);
        try std.testing.expectApproxEqAbs(@as(f32, 1.0), cam.right.len(), 1e-3);
        try std.testing.expectApproxEqAbs(@as(f32, 1.0), cam.up.len(), 1e-3);
        try std.testing.expect(@abs(cam.fwd.dot(cam.right)) < 1e-3);
    }

    try std.testing.expect(finished);
    try std.testing.expect(!cs.active);
    try std.testing.expect(saw_lock);
    try std.testing.expect(saw_flow);
    try std.testing.expect(saw_tick);
    try std.testing.expect(saw_complete);
    try std.testing.expect(saw_detach);
    try std.testing.expect(saw_cockpit_shot);
    try std.testing.expectApproxEqAbs(@as(f32, 0.35), cs.current_fuel, 1e-5);
}

test "skipping fuel drone cutscene finishes fuel delivery cleanly" {
    var cs = FuelDroneCutscene{};
    cs.start(m.Mat4.identity, 0.05, 1.0, 85.0, false);
    _ = cs.step(1.2);
    try std.testing.expect(cs.canSkip());
    const final_fuel = cs.skip();
    try std.testing.expect(!cs.active);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), final_fuel, 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), cs.current_fuel, 1e-5);
}

test "fuel_drone.dfs and skiff_cockpit.dfs parse and compile with refueling port and boom" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const dfs_parser = @import("scene/dfs_parser.zig");
    const eval = @import("scene/evaluator.zig");

    const paths = [_][]const u8{
        "workspaces/fuel_drone.dfs",
        "workspaces/skiff_cockpit.dfs",
        "workspaces/quincy_hub.dfs",
    };
    for (paths) |path| {
        const src = try std.Io.Dir.cwd().readFileAllocOptions(io, path, gpa, .limited(4 * 1024 * 1024), .of(u8), 0);
        defer gpa.free(src);
        var parsed = try dfs_parser.parseScene(gpa, src, path);
        switch (parsed) {
            .err => |*diag| {
                defer diag.deinit();
                std.debug.print("parse error: {s}\n", .{diag.owned_msg});
                return error.TestUnexpectedResult;
            },
            .ok => |*scene| {
                defer scene.deinit();
                var comp = try eval.compileWorkspace(gpa, scene);
                defer comp.deinit();
                try std.testing.expect(comp.vertices.len > 0);
                try std.testing.expect(comp.indices.len > 0);
            },
        }
    }
}

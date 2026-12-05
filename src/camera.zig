const std = @import("std");
const math = std.math;
const m = @import("math.zig");

pub const CameraMode = enum {
    seated,
    walk,
    orbit,
    fly,
    /// Piloted skiff / vehicle — thrust burns fuel; not free-roam.
    vehicle,

    pub fn label(self: CameraMode) []const u8 {
        return switch (self) {
            .seated => "Seated",
            .walk => "Walk",
            .orbit => "Orbit",
            .fly => "Free Roam",
            .vehicle => "Skiff",
        };
    }

    pub fn isGrounded(self: CameraMode) bool {
        return self == .seated or self == .walk;
    }
};

pub const GlancePreset = struct {
    name: []const u8 = "Desk",
    yaw_deg: f32 = 0.0,
    pitch_deg: f32 = -8.0,
    lean: f32 = 0.0,
    fov_deg: f32 = 58.0,
};

pub const CameraSpec = struct {
    mode: CameraMode = .seated,
    seat_eye: m.Vec3 = m.Vec3.init(0.0, 1.24, 1.18),
    target: m.Vec3 = m.Vec3.init(0.0, 1.02, -0.35),
    distance: f32 = 3.2,
    yaw_deg: f32 = 0.0,
    pitch_deg: f32 = -8.0,
    fov_deg: f32 = 58.0,
    walk_speed: f32 = 1.35,
    /// Perspective far clip (metres). Space / city scenes use much larger values.
    far: f32 = 160.0,
    has_bounds: bool = false,
    bounds_min_x: f32 = -1.75,
    bounds_max_x: f32 = 1.75,
    bounds_min_z: f32 = -0.65,
    bounds_max_z: f32 = 1.65,
};

pub const CameraBasis = struct {
    pos: m.Vec3,
    right: m.Vec3,
    up: m.Vec3,
    fwd: m.Vec3,
    fov_deg: f32,
    fov_tan: f32,
    near: f32 = 0.06,
    far: f32 = 160.0,

    pub fn viewProj(self: CameraBasis, aspect: f32) m.Mat4 {
        const view = m.Mat4.lookAt(self.pos, self.pos.add(self.fwd), self.up);
        const proj = m.Mat4.perspective(self.fov_deg, aspect, self.near, self.far);
        return proj.mul(view);
    }
};

pub const Pose = struct {
    pos: m.Vec3 = m.Vec3.init(0.0, 1.24, 1.18),
    target: m.Vec3 = m.Vec3.init(0.0, 1.02, -0.35),
    yaw: f32 = 0.0, // 0 = looking along -Z (at the desk), +yaw turns left, -yaw turns right
    pitch: f32 = math.degreesToRadians(-8.0),
    distance: f32 = 1.6,
    fov_deg: f32 = 58.0,

    pub fn fromLookAt(eye: m.Vec3, target: m.Vec3, fov_deg: f32) Pose {
        const rel = target.sub(eye);
        const dist = @max(rel.len(), 0.01);
        const dir = rel.scale(1.0 / dist);
        const pitch = math.asin(m.clamp(dir.y, -0.99, 0.99));
        const yaw = math.atan2(-dir.x, -dir.z);
        return .{
            .pos = eye,
            .target = target,
            .yaw = yaw,
            .pitch = pitch,
            .distance = dist,
            .fov_deg = fov_deg,
        };
    }

    pub fn fromAngles(eye: m.Vec3, yaw_deg: f32, pitch_deg: f32, fov_deg: f32) Pose {
        const y = math.degreesToRadians(yaw_deg);
        const p = math.degreesToRadians(pitch_deg);
        const fwd = lookForward(y, p);
        return .{
            .pos = eye,
            .target = eye.add(fwd.scale(1.5)),
            .yaw = y,
            .pitch = p,
            .distance = 1.5,
            .fov_deg = fov_deg,
        };
    }

    pub fn lerp(a: Pose, b: Pose, t: f32) Pose {
        const pos = a.pos.lerp(b.pos, t);
        const dyaw = wrapPi(b.yaw - a.yaw);
        const yaw = wrapPi(a.yaw + dyaw * t);
        const pitch = m.lerp(a.pitch, b.pitch, t);
        const dist = m.lerp(a.distance, b.distance, t);
        const fov = m.lerp(a.fov_deg, b.fov_deg, t);
        const fwd = lookForward(yaw, pitch);
        return .{
            .pos = pos,
            .target = pos.add(fwd.scale(@max(dist, 0.5))),
            .yaw = yaw,
            .pitch = pitch,
            .distance = dist,
            .fov_deg = fov,
        };
    }
};

pub const CameraInput = struct {
    move_fwd: f32 = 0,
    move_right: f32 = 0,
    move_up: f32 = 0,
    boost: bool = false,
    /// One-shot jump request (walk mode).
    jump: bool = false,

    look_dx: f32 = 0,
    look_dy: f32 = 0,
    pan_dx: f32 = 0,
    pan_dy: f32 = 0,
    zoom_delta: f32 = 0,

    viewport_h: f32 = 800,
    mouse_sens: f32 = 1.0,
    invert_y: bool = false,
    fly_speed: f32 = 2.6,
};

/// Direction camera looks for given `(yaw, pitch)`:
/// `yaw = 0, pitch = 0` looks straight ahead along `-Z` (directly at the workstation desk).
/// Positive `pitch` tilts gaze UP (`+Y`), negative `pitch` tilts gaze DOWN (`-Y`).
/// Positive `yaw` turns gaze LEFT (`-X`), negative `yaw` turns gaze RIGHT (`+X`).
pub fn lookForward(yaw: f32, pitch: f32) m.Vec3 {
    const cp = @cos(pitch);
    const sp = @sin(pitch);
    const cy = @cos(yaw);
    const sy = @sin(yaw);
    return m.Vec3.init(-sy * cp, sp, -cy * cp).normalize();
}

pub fn poseToBasis(p: Pose) CameraBasis {
    return poseToBasisFar(p, 160.0);
}

pub fn poseToBasisFar(p: Pose, far: f32) CameraBasis {
    const delta = p.target.sub(p.pos);
    const fwd = if (delta.lenSq() > 1e-6) delta.normalize() else lookForward(p.yaw, p.pitch);
    const world_up = if (@abs(fwd.y) > 0.995) m.Vec3.init(0, 0, if (fwd.y > 0) 1.0 else -1.0) else m.Vec3.up;
    const right = fwd.cross(world_up).normalize();
    const up = right.cross(fwd).normalize();
    const fov_tan = @tan(math.degreesToRadians(p.fov_deg) * 0.5);
    return .{
        .pos = p.pos,
        .right = right,
        .up = up,
        .fwd = fwd,
        .fov_deg = p.fov_deg,
        .fov_tan = fov_tan,
        .near = if (far > 1000.0) 0.5 else 0.06,
        .far = @max(far, 1.0),
    };
}

/// Maximum number of extra walkable rectangles (opened up by stitched add-on links & city tiles).
pub const MAX_EXTRA_BOUNDS: usize = 32;

pub const WalkBounds = struct {
    min_x: f32,
    max_x: f32,
    min_z: f32,
    max_z: f32,

    fn contains(self: WalkBounds, x: f32, z: f32) bool {
        return x >= self.min_x and x <= self.max_x and z >= self.min_z and z <= self.max_z;
    }

    fn clampPoint(self: WalkBounds, x: f32, z: f32) [2]f32 {
        return .{ m.clamp(x, self.min_x, self.max_x), m.clamp(z, self.min_z, self.max_z) };
    }
};

pub const SeatedController = struct {
    seat_anchor: m.Vec3 = m.Vec3.init(0.0, 1.24, 1.18),
    scoot_offset: m.Vec3 = m.Vec3.zero,
    yaw: f32 = 0.0,
    pitch: f32 = math.degreesToRadians(-8.0),
    lean: f32 = 0.0, // -0.25 (lean back) .. +0.62 (lean in close to inspect screens)
    base_fov_deg: f32 = 58.0,
    walk_speed: f32 = 1.35,
    /// Vertical hop velocity while walking (m/s).
    vel_y: f32 = 0.0,
    has_bounds: bool = false,
    bounds_min_x: f32 = -1.75,
    bounds_max_x: f32 = 1.75,
    bounds_min_z: f32 = -0.65,
    bounds_max_z: f32 = 1.65,
    /// Additional walkable rectangles (union with the primary bounds), e.g. a stitched lift car.
    extra_bounds: [MAX_EXTRA_BOUNDS]WalkBounds = undefined,
    extra_count: usize = 0,

    /// Clamp a floor position to the walkable union (primary bounds + extra rectangles).
    pub fn clampWalkable(self: *const SeatedController, x: f32, z: f32) [2]f32 {
        const primary = WalkBounds{
            .min_x = self.bounds_min_x,
            .max_x = self.bounds_max_x,
            .min_z = self.bounds_min_z,
            .max_z = self.bounds_max_z,
        };
        if (self.extra_count == 0) return primary.clampPoint(x, z);
        if (primary.contains(x, z)) return .{ x, z };
        for (self.extra_bounds[0..self.extra_count]) |eb| {
            if (eb.contains(x, z)) return .{ x, z };
        }
        var best = primary.clampPoint(x, z);
        var best_d = (best[0] - x) * (best[0] - x) + (best[1] - z) * (best[1] - z);
        for (self.extra_bounds[0..self.extra_count]) |eb| {
            const c = eb.clampPoint(x, z);
            const d = (c[0] - x) * (c[0] - x) + (c[1] - z) * (c[1] - z);
            if (d < best_d) {
                best = c;
                best_d = d;
            }
        }
        return best;
    }

    pub fn currentPose(self: *const SeatedController) Pose {
        const fwd = lookForward(self.yaw, self.pitch);
        const flat_fwd = m.Vec3.init(-@sin(self.yaw), 0.0, -@cos(self.yaw)).normalize();
        // Subtle natural neck pivot + lean-in along gaze so looking around feels grounded and embodied
        const neck_offset = flat_fwd.scale(0.07).add(fwd.scale(self.lean));
        const eye = self.seat_anchor.add(self.scoot_offset).add(neck_offset);
        const zoom_fov = m.clamp(self.base_fov_deg - @max(self.lean, 0.0) * 28.0, 30.0, 78.0);
        return .{
            .pos = eye,
            .target = eye.add(fwd.scale(1.5)),
            .yaw = self.yaw,
            .pitch = self.pitch,
            .distance = 1.5,
            .fov_deg = zoom_fov,
        };
    }

    pub fn update(self: *SeatedController, input: *const CameraInput, dt: f32) Pose {
        const sens = 0.0036 * input.mouse_sens;
        const y_sign: f32 = if (input.invert_y) 1.0 else -1.0;

        self.yaw = wrapPi(self.yaw - input.look_dx * sens);
        self.pitch = m.clamp(self.pitch + input.look_dy * sens * y_sign, -1.32, 1.28);

        // Scroll wheel leans in / zooms smoothly toward whatever screen or shelf you're looking at
        if (@abs(input.zoom_delta) > 1e-5) {
            self.lean = m.clamp(self.lean - input.zoom_delta * 0.09, -0.28, 0.68);
        }

        // Right/middle drag subtly shifts seated head position (lean left/right/up/down)
        if (@abs(input.pan_dx) > 1e-5 or @abs(input.pan_dy) > 1e-5) {
            const b = poseToBasis(self.currentPose());
            const px_scale: f32 = 0.0018;
            self.scoot_offset = self.scoot_offset
                .sub(b.right.scale(input.pan_dx * px_scale))
                .add(b.up.scale(input.pan_dy * px_scale));
        }

        // WASD + Q/E lets you scoot in chair or walk around room floor (clamped to room comfort bounds)
        if (@abs(input.move_fwd) > 1e-4 or @abs(input.move_right) > 1e-4 or @abs(input.move_up) > 1e-4) {
            const sy = @sin(self.yaw);
            const cy = @cos(self.yaw);
            const fwd_xz = m.Vec3.init(-sy, 0, -cy);
            const right_xz = m.Vec3.init(cy, 0, -sy);
            const base_spd = @max(self.walk_speed, 0.25);
            const spd: f32 = (if (input.boost) base_spd * 2.05 else base_spd) * dt;
            self.scoot_offset = self.scoot_offset
                .add(fwd_xz.scale(input.move_fwd * spd))
                .add(right_xz.scale(input.move_right * spd))
                .add(m.Vec3.up.scale(input.move_up * spd * 0.55));
        }

        // Space jump (walk / scoot) — short hop with gravity
        const grounded = self.scoot_offset.y <= 0.02 and self.vel_y <= 0.05;
        if (input.jump and grounded and self.walk_speed > 0.05) {
            self.vel_y = 3.35;
        }
        self.vel_y -= 14.0 * dt;
        self.scoot_offset.y += self.vel_y * dt;
        if (self.scoot_offset.y < 0.0) {
            self.scoot_offset.y = 0.0;
            self.vel_y = 0.0;
        }

        if (self.has_bounds) {
            const c = self.clampWalkable(self.seat_anchor.x + self.scoot_offset.x, self.seat_anchor.z + self.scoot_offset.z);
            self.scoot_offset.x = c[0] - self.seat_anchor.x;
            self.scoot_offset.z = c[1] - self.seat_anchor.z;
            self.scoot_offset.y = m.clamp(self.scoot_offset.y, 0.0, 0.95);
        } else {
            self.scoot_offset.x = m.clamp(self.scoot_offset.x, -1.75, 1.75);
            self.scoot_offset.y = m.clamp(self.scoot_offset.y, 0.0, 0.95);
            self.scoot_offset.z = m.clamp(self.scoot_offset.z, -0.65, 1.65);
        }

        return self.currentPose();
    }
};

pub const OrbitController = struct {
    target: m.Vec3 = m.Vec3.init(0.0, 0.95, -0.25),
    distance: f32 = 3.4,
    yaw: f32 = math.degreesToRadians(-24.0),
    pitch: f32 = math.degreesToRadians(-20.0),
    fov_deg: f32 = 50.0,

    pub fn currentPose(self: *const OrbitController) Pose {
        const fwd = lookForward(self.yaw, self.pitch);
        const pos = self.target.sub(fwd.scale(self.distance));
        return .{
            .pos = pos,
            .target = self.target,
            .yaw = self.yaw,
            .pitch = self.pitch,
            .distance = self.distance,
            .fov_deg = self.fov_deg,
        };
    }

    pub fn enter(self: *OrbitController, from: Pose, fallback_target: m.Vec3) void {
        self.target = fallback_target;
        const rel = self.target.sub(from.pos);
        const dist = m.clamp(rel.len(), 1.2, 18.0);
        const dir = rel.scale(1.0 / dist);
        self.distance = dist;
        self.pitch = m.clamp(math.asin(m.clamp(dir.y, -0.98, 0.98)), -1.42, 0.45);
        self.yaw = math.atan2(-dir.x, -dir.z);
        self.fov_deg = 50.0;
    }

    pub fn update(self: *OrbitController, input: *const CameraInput) Pose {
        const sens = 0.0055 * input.mouse_sens;
        const y_sign: f32 = if (input.invert_y) 1.0 else -1.0;

        self.yaw = wrapPi(self.yaw - input.look_dx * sens);
        self.pitch = m.clamp(self.pitch + input.look_dy * sens * y_sign, -1.45, 0.65);

        if (@abs(input.pan_dx) > 1e-5 or @abs(input.pan_dy) > 1e-5) {
            const b = poseToBasis(self.currentPose());
            const fov_tan = @tan(math.degreesToRadians(self.fov_deg) * 0.5);
            const world_per_px = (2.0 * self.distance * fov_tan) / @max(input.viewport_h, 1.0);
            self.target = self.target
                .sub(b.right.scale(input.pan_dx * world_per_px))
                .add(b.up.scale(input.pan_dy * world_per_px));
        }

        if (@abs(input.zoom_delta) > 1e-5) {
            self.distance = m.clamp(self.distance * @exp(input.zoom_delta * 0.11), 0.55, 28.0);
        }

        return self.currentPose();
    }
};

pub const FlyController = struct {
    pos: m.Vec3 = m.Vec3.init(0.0, 1.35, 1.35),
    yaw: f32 = 0.0,
    pitch: f32 = math.degreesToRadians(-8.0),
    fov_deg: f32 = 58.0,
    speed_mult: f32 = 1.0,

    pub fn enter(self: *FlyController, from: Pose) void {
        self.pos = from.pos;
        self.yaw = from.yaw;
        self.pitch = m.clamp(from.pitch, -1.48, 1.48);
        self.fov_deg = m.clamp(from.fov_deg, 42.0, 75.0);
    }

    pub fn update(self: *FlyController, input: *const CameraInput, dt: f32) Pose {
        const sens = 0.0034 * input.mouse_sens;
        const y_sign: f32 = if (input.invert_y) 1.0 else -1.0;

        self.yaw = wrapPi(self.yaw - input.look_dx * sens);
        self.pitch = m.clamp(self.pitch + input.look_dy * sens * y_sign, -1.48, 1.48);

        if (@abs(input.zoom_delta) > 1e-5) {
            self.speed_mult = m.clamp(self.speed_mult * @exp(-input.zoom_delta * 0.10), 0.2, 6.0);
        }

        const fwd = lookForward(self.yaw, self.pitch);
        const right = fwd.cross(m.Vec3.up).normalize();
        const speed = input.fly_speed * self.speed_mult * (if (input.boost) @as(f32, 2.6) else @as(f32, 1.0));

        var move = m.Vec3.zero;
        move = move.add(fwd.scale(input.move_fwd));
        move = move.add(right.scale(input.move_right));
        move = move.add(m.Vec3.up.scale(input.move_up));
        self.pos = self.pos.add(move.scale(speed * dt));

        return .{
            .pos = self.pos,
            .target = self.pos.add(fwd.scale(2.0)),
            .yaw = self.yaw,
            .pitch = self.pitch,
            .distance = 2.0,
            .fov_deg = self.fov_deg,
        };
    }
};

pub const Camera = struct {
    seated_ctrl: SeatedController = .{},
    orbit_ctrl: OrbitController = .{},
    fly_ctrl: FlyController = .{},

    active_mode: CameraMode = .seated,
    home: CameraSpec = .{},
    /// Boarded in a hangar/apron skiff: look-only cockpit seat (no walk-away).
    cockpit_locked: bool = false,
    /// Ship attitude. Head look is added on top and never rotates the hull.
    hull_yaw: f32 = 0,
    hull_pitch: f32 = 0,
    /// Body axes. Pitch and roll integrate here so the nose, not the head, is the flight path.
    hull_fwd: m.Vec3 = m.Vec3.init(0, 0, -1),
    hull_right: m.Vec3 = m.Vec3.init(1, 0, 0),
    hull_up: m.Vec3 = m.Vec3.init(0, 1, 0),
    /// 0..1, held. E raises it, Q lowers it. Speed follows this, not the stick.
    throttle: f32 = 0,
    /// Metres per second along hull_fwd.
    airspeed: f32 = 0,
    /// View offset from the hull while flying the skiff.
    head_yaw: f32 = 0,
    head_pitch: f32 = 0,

    cur_pose: Pose = .{},
    goal_pose: Pose = .{},

    pub fn modeName(self: *const Camera) []const u8 {
        if (self.cockpit_locked) return "Skiff Seat";
        return self.active_mode.label();
    }

    pub fn primaryGroundedMode(self: *const Camera) CameraMode {
        return if (self.home.mode == .walk) .walk else .seated;
    }

    /// Snap into a look-only cockpit seat (boarded skiff on a walkable scene).
    pub fn enterCockpit(self: *Camera, eye: m.Vec3, yaw_deg: f32, pitch_deg: f32) void {
        self.cockpit_locked = true;
        self.active_mode = .seated;
        self.seated_ctrl.seat_anchor = eye;
        self.seated_ctrl.scoot_offset = m.Vec3.zero;
        self.seated_ctrl.vel_y = 0.0;
        self.seated_ctrl.lean = 0.0;
        self.seated_ctrl.yaw = math.degreesToRadians(yaw_deg);
        self.seated_ctrl.pitch = m.clamp(math.degreesToRadians(pitch_deg), -1.32, 1.28);
        self.seated_ctrl.has_bounds = true;
        self.seated_ctrl.bounds_min_x = eye.x - 0.08;
        self.seated_ctrl.bounds_max_x = eye.x + 0.08;
        self.seated_ctrl.bounds_min_z = eye.z - 0.08;
        self.seated_ctrl.bounds_max_z = eye.z + 0.08;
        self.seated_ctrl.extra_count = 0;
        self.seated_ctrl.walk_speed = 0.0;
        self.setHullFromEuler(self.seated_ctrl.yaw, 0);
        self.throttle = 0;
        self.airspeed = 0;
        self.head_yaw = 0;
        self.head_pitch = 0;
        self.goal_pose = self.cockpitPose();
        self.cur_pose = self.goal_pose;
    }

    /// Eye stays on the seat. Yaw and pitch are the head, not the ship.
    fn cockpitPose(self: *const Camera) Pose {
        const eye = self.seated_ctrl.seat_anchor.add(lookForward(self.hull_yaw, 0).scale(self.seated_ctrl.lean));
        const look = lookForward(self.seated_ctrl.yaw, self.seated_ctrl.pitch);
        return .{
            .pos = eye,
            .target = eye.add(look.scale(1.5)),
            .yaw = self.seated_ctrl.yaw,
            .pitch = self.seated_ctrl.pitch,
            .distance = 1.5,
            .fov_deg = self.seated_ctrl.base_fov_deg,
        };
    }

    fn clampCockpitHead(self: *Camera) void {
        const max_yaw: f32 = 2.05;
        const rel = wrapPi(self.seated_ctrl.yaw - self.hull_yaw);
        self.seated_ctrl.yaw = wrapPi(self.hull_yaw + m.clamp(rel, -max_yaw, max_yaw));
        self.seated_ctrl.pitch = m.clamp(self.seated_ctrl.pitch, -0.95, 0.72);
        self.seated_ctrl.lean = m.clamp(self.seated_ctrl.lean, -0.02, 0.05);
    }

    /// Leave the cockpit seat and restore the scene home walk/seat anchor.
    pub fn exitCockpit(self: *Camera) void {
        if (!self.cockpit_locked) return;
        self.cockpit_locked = false;
        self.setFromSpec(self.home, false);
    }

    pub fn setMode(self: *Camera, next_mode: CameraMode) void {
        if (self.cockpit_locked and next_mode != .seated and next_mode != .vehicle) return;
        if (self.active_mode == next_mode) return;
        const from = self.cur_pose;
        self.active_mode = next_mode;
        switch (next_mode) {
            .seated, .walk => {
                // Keep gaze angle if reasonable, return to anchor
                self.seated_ctrl.scoot_offset = m.Vec3.zero;
                self.seated_ctrl.lean = 0.0;
                self.seated_ctrl.yaw = math.degreesToRadians(self.home.yaw_deg);
                self.seated_ctrl.pitch = math.degreesToRadians(self.home.pitch_deg);
                self.goal_pose = self.seated_ctrl.currentPose();
            },
            .orbit => {
                self.orbit_ctrl.enter(from, self.home.target);
                self.goal_pose = self.orbit_ctrl.currentPose();
            },
            .fly, .vehicle => {
                if (next_mode == .vehicle) {
                    self.cockpit_locked = false;
                    var hull_pose = from;
                    hull_pose.yaw = self.hull_yaw;
                    hull_pose.pitch = self.hull_pitch;
                    self.fly_ctrl.enter(hull_pose);
                    self.head_yaw = wrapPi(from.yaw - self.hull_yaw);
                    self.head_pitch = m.clamp(from.pitch - self.hull_pitch, -0.7, 0.55);
                    self.fly_ctrl.yaw = self.hull_yaw;
                    self.fly_ctrl.pitch = self.hull_pitch;
                } else {
                    self.fly_ctrl.enter(from);
                }
            },
        }
    }

    pub fn cycleMode(self: *Camera) void {
        if (self.cockpit_locked) return;
        switch (self.active_mode) {
            .seated, .walk => self.setMode(.fly),
            .fly => self.setMode(.orbit),
            .orbit => self.setMode(self.primaryGroundedMode()),
            .vehicle => {}, // stay in skiff until disembark
        }
    }

    pub fn setFromSpec(self: *Camera, spec: CameraSpec, instant: bool) void {
        self.home = spec;
        self.cockpit_locked = false;
        const prev_extra = self.seated_ctrl.extra_bounds;
        const prev_extra_count = self.seated_ctrl.extra_count;
        self.seated_ctrl = .{
            .seat_anchor = spec.seat_eye,
            .scoot_offset = m.Vec3.zero,
            .yaw = math.degreesToRadians(spec.yaw_deg),
            .pitch = m.clamp(math.degreesToRadians(spec.pitch_deg), -1.32, 1.28),
            .lean = 0.0,
            .base_fov_deg = m.clamp(spec.fov_deg, 28.0, 85.0),
            .walk_speed = spec.walk_speed,
            .has_bounds = spec.has_bounds,
            .bounds_min_x = spec.bounds_min_x,
            .bounds_max_x = spec.bounds_max_x,
            .bounds_min_z = spec.bounds_min_z,
            .bounds_max_z = spec.bounds_max_z,
        };
        // Stitched add-ons (lift car, ...) keep their walkable floor across anchor resets.
        self.seated_ctrl.extra_bounds = prev_extra;
        self.seated_ctrl.extra_count = prev_extra_count;
        self.orbit_ctrl = .{
            .target = spec.target,
            .distance = @max(spec.distance, 0.8),
            .yaw = math.degreesToRadians(spec.yaw_deg),
            .pitch = m.clamp(math.degreesToRadians(spec.pitch_deg), -1.42, 0.65),
            .fov_deg = m.clamp(spec.fov_deg, 28.0, 85.0),
        };

        self.active_mode = spec.mode;
        const init_pose = switch (spec.mode) {
            .seated, .walk => self.seated_ctrl.currentPose(),
            .orbit => self.orbit_ctrl.currentPose(),
            .fly, .vehicle => blk: {
                const sp = self.seated_ctrl.currentPose();
                self.setHullFromEuler(sp.yaw, sp.pitch);
                self.throttle = 0;
                self.airspeed = 0;
                self.head_yaw = 0;
                self.head_pitch = 0;
                self.fly_ctrl.enter(sp);
                break :blk sp;
            },
        };
        self.goal_pose = init_pose;
        if (instant) {
            self.cur_pose = init_pose;
        }
    }

    pub fn resetHome(self: *Camera) void {
        self.setFromSpec(self.home, false);
    }

    /// Replace the extra walkable rectangles (union with the scene's primary `.bounds`).
    /// Extra rectangles only matter for bounded (walk/seated) scenes.
    pub fn setExtraBounds(self: *Camera, rects: []const WalkBounds) void {
        const n = @min(rects.len, MAX_EXTRA_BOUNDS);
        @memcpy(self.seated_ctrl.extra_bounds[0..n], rects[0..n]);
        self.seated_ctrl.extra_count = n;
    }

    /// Glance smoothly toward a specific station while grounded!
    pub fn applyGlance(self: *Camera, yaw_deg: f32, pitch_deg: f32, lean: f32) void {
        self.active_mode = self.primaryGroundedMode();
        self.seated_ctrl.scoot_offset = m.Vec3.zero;
        self.seated_ctrl.yaw = math.degreesToRadians(yaw_deg);
        self.seated_ctrl.pitch = math.degreesToRadians(pitch_deg);
        self.seated_ctrl.lean = lean;
        self.goal_pose = self.seated_ctrl.currentPose();
    }

    pub fn update(self: *Camera, input: *const CameraInput, dt: f32) void {
        var locked_in = input.*;
        if (self.cockpit_locked) {
            // Look + lean only — no walking / jumping out of the skiff while boarded.
            locked_in.move_fwd = 0;
            locked_in.move_right = 0;
            locked_in.move_up = 0;
            locked_in.jump = false;
            locked_in.pan_dx = 0;
            locked_in.pan_dy = 0;
        }
        const use_input = if (self.cockpit_locked) &locked_in else input;
        self.goal_pose = switch (self.active_mode) {
            .seated, .walk => self.seated_ctrl.update(use_input, dt),
            .orbit => self.orbit_ctrl.update(use_input),
            .fly => self.fly_ctrl.update(use_input, dt),
            .vehicle => self.updateVehicle(use_input, dt),
        };
        if (self.cockpit_locked) {
            self.clampCockpitHead();
            self.goal_pose = self.cockpitPose();
            self.cur_pose = self.goal_pose;
            return;
        }
        if (self.active_mode == .vehicle) {
            self.cur_pose = self.goal_pose;
            return;
        }

        const rate: f32 = if (self.active_mode == .fly) 24.0 else 16.0;
        const k = 1.0 - @exp(-rate * m.clamp(dt, 0.001, 0.1));

        self.cur_pose.pos = self.cur_pose.pos.lerp(self.goal_pose.pos, k);
        self.cur_pose.distance = m.lerp(self.cur_pose.distance, self.goal_pose.distance, k);
        self.cur_pose.fov_deg = m.lerp(self.cur_pose.fov_deg, self.goal_pose.fov_deg, k);

        const dyaw = wrapPi(self.goal_pose.yaw - self.cur_pose.yaw);
        self.cur_pose.yaw = wrapPi(self.cur_pose.yaw + dyaw * k);
        self.cur_pose.pitch = m.lerp(self.cur_pose.pitch, self.goal_pose.pitch, k);

        if (self.active_mode == .orbit) {
            self.cur_pose.target = self.cur_pose.target.lerp(self.goal_pose.target, k);
            const fwd = lookForward(self.cur_pose.yaw, self.cur_pose.pitch);
            self.cur_pose.pos = self.cur_pose.target.sub(fwd.scale(self.cur_pose.distance));
        } else {
            const fwd = lookForward(self.cur_pose.yaw, self.cur_pose.pitch);
            self.cur_pose.target = self.cur_pose.pos.add(fwd.scale(1.5));
        }
    }

    pub fn basis(self: *const Camera) CameraBasis {
        return poseToBasisFar(self.cur_pose, self.home.far);
    }

    /// Flying the skiff. Mouse looks. W/S pitch, A/D roll, E/Q throttle. Velocity is along the nose.
    fn updateVehicle(self: *Camera, input: *const CameraInput, dt: f32) Pose {
        const sens = 0.0032 * input.mouse_sens;
        const y_sign: f32 = if (input.invert_y) 1.0 else -1.0;
        self.head_yaw = m.clamp(wrapPi(self.head_yaw - input.look_dx * sens), -1.9, 1.9);
        self.head_pitch = m.clamp(self.head_pitch + input.look_dy * sens * y_sign, -0.65, 0.5);

        // W (move_fwd > 0) pitches the nose down. D (move_right > 0) drops the right wing.
        const pitch_rate = -input.move_fwd * 0.85 * dt;
        const roll_rate = input.move_right * 1.35 * dt;
        self.rotateHull(pitch_rate, roll_rate);

        self.throttle = m.clamp(self.throttle + input.move_up * 0.55 * dt, 0.0, 1.0);
        const boost: f32 = if (input.boost) 2.4 else 1.0;
        const target = self.throttle * input.fly_speed * self.fly_ctrl.speed_mult * boost;
        const k = 1.0 - @exp(-1.8 * m.clamp(dt, 0.001, 0.1));
        self.airspeed = m.lerp(self.airspeed, target, k);
        self.fly_ctrl.pos = self.fly_ctrl.pos.add(self.hull_fwd.scale(self.airspeed * dt));

        const att = self.attitude();
        self.hull_yaw = math.degreesToRadians(att.yaw_deg);
        self.hull_pitch = math.degreesToRadians(att.pitch_deg);
        self.fly_ctrl.yaw = self.hull_yaw;
        self.fly_ctrl.pitch = self.hull_pitch;

        const vb = self.vehicleBasis();
        const look_pitch = std.math.asin(m.clamp(vb.fwd.y, -1.0, 1.0));
        const look_yaw = std.math.atan2(-vb.fwd.x, -vb.fwd.z);
        return .{
            .pos = vb.pos,
            .target = vb.pos.add(vb.fwd.scale(2.0)),
            .yaw = look_yaw,
            .pitch = look_pitch,
            .distance = 2.0,
            .fov_deg = self.fly_ctrl.fov_deg,
        };
    }

    fn setHullFromEuler(self: *Camera, yaw: f32, pitch: f32) void {
        self.hull_yaw = yaw;
        self.hull_pitch = pitch;
        self.hull_fwd = lookForward(yaw, pitch);
        const world_up = if (@abs(self.hull_fwd.y) > 0.98) m.Vec3.init(0, 0, 1) else m.Vec3.up;
        self.hull_right = self.hull_fwd.cross(world_up).normalize();
        self.hull_up = self.hull_right.cross(self.hull_fwd).normalize();
    }

    /// Positive pitch raises the nose (about right). Positive roll drops the right wing (about forward).
    fn rotateHull(self: *Camera, pitch_ang: f32, roll_ang: f32) void {
        self.hull_fwd = rotateAbout(self.hull_fwd, self.hull_right, pitch_ang).normalize();
        self.hull_up = rotateAbout(self.hull_up, self.hull_right, pitch_ang).normalize();
        self.hull_right = rotateAbout(self.hull_right, self.hull_fwd, roll_ang).normalize();
        self.hull_up = rotateAbout(self.hull_up, self.hull_fwd, roll_ang).normalize();
        self.hull_fwd = self.hull_fwd.normalize();
        self.hull_right = self.hull_fwd.cross(self.hull_up).normalize();
        self.hull_up = self.hull_right.cross(self.hull_fwd).normalize();
    }

    pub const Attitude = struct {
        yaw_deg: f32,
        pitch_deg: f32,
        roll_deg: f32,
    };

    /// Nose angles for the cockpit instruments. Positive pitch is nose up. Positive roll drops the right wing.
    pub fn attitude(self: *const Camera) Attitude {
        const fwd = self.hull_fwd;
        const pitch = std.math.asin(m.clamp(fwd.y, -1.0, 1.0));
        const yaw = std.math.atan2(-fwd.x, -fwd.z);
        const world_up = if (@abs(fwd.y) > 0.98)
            m.Vec3.init(0, 0, if (fwd.y > 0) 1 else -1)
        else
            m.Vec3.up;
        const r0 = fwd.cross(world_up);
        var roll: f32 = 0;
        if (r0.lenSq() > 1e-6) {
            const right0 = r0.normalize();
            const up0 = right0.cross(fwd).normalize();
            roll = std.math.atan2(-self.hull_right.dot(up0), self.hull_right.dot(right0));
        }
        return .{
            .yaw_deg = std.math.radiansToDegrees(yaw),
            .pitch_deg = std.math.radiansToDegrees(pitch),
            .roll_deg = std.math.radiansToDegrees(roll),
        };
    }

    /// Eye basis while flying: hull attitude plus head look. Roll banks the horizon.
    pub fn vehicleBasis(self: *const Camera) CameraBasis {
        const hy = self.head_yaw;
        const hp = self.head_pitch;
        const cy = @cos(hy);
        const sy = @sin(hy);
        const cp = @cos(hp);
        const sp = @sin(hp);
        var look = self.hull_fwd.scale(cy * cp).sub(self.hull_right.scale(sy * cp)).add(self.hull_up.scale(sp));
        if (look.lenSq() < 1e-8) look = self.hull_fwd else look = look.normalize();
        var up_hint = self.hull_up.scale(cp).sub(self.hull_fwd.scale(sp));
        if (up_hint.lenSq() < 1e-8) up_hint = self.hull_up else up_hint = up_hint.normalize();
        const right = look.cross(up_hint).normalize();
        const up = right.cross(look).normalize();
        const far = @max(self.home.far, 1.0);
        const fov = self.fly_ctrl.fov_deg;
        return .{
            .pos = self.fly_ctrl.pos,
            .right = right,
            .up = up,
            .fwd = look,
            .fov_deg = fov,
            .fov_tan = @tan(math.degreesToRadians(fov) * 0.5),
            .near = if (far > 1000.0) 0.5 else 0.06,
            .far = far,
        };
    }
};

fn rotateAbout(v: m.Vec3, axis: m.Vec3, ang: f32) m.Vec3 {
    const c = @cos(ang);
    const s = @sin(ang);
    return v.scale(c).add(axis.cross(v).scale(s)).add(axis.scale(axis.dot(v) * (1.0 - c)));
}

fn wrapPi(a: f32) f32 {
    var x = @mod(a + math.pi, math.tau);
    if (x < 0) x += math.tau;
    return x - math.pi;
}

test "seated camera looks at desk and turns smoothly" {
    var cam = Camera{};
    cam.setFromSpec(.{
        .mode = .seated,
        .seat_eye = m.Vec3.init(0, 1.24, 1.2),
        .yaw_deg = 0,
        .pitch_deg = 0,
        .fov_deg = 60,
    }, true);
    const b0 = cam.basis();
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), b0.fwd.x, 1e-4);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), b0.fwd.y, 1e-4);
    try std.testing.expectApproxEqAbs(@as(f32, -1.0), b0.fwd.z, 1e-4);

    // Glance left (+45 deg yaw -> looks toward -X, -Z)
    cam.applyGlance(45.0, -10.0, 0.2);
    for (0..40) |_| cam.update(&.{}, 0.05);
    const b1 = cam.basis();
    try std.testing.expect(b1.fwd.x < -0.5);
    try std.testing.expect(b1.fwd.y < -0.1);
}

test "walkable union lets the player cross into stitched extra rectangles only" {
    var cam = Camera{};
    cam.setFromSpec(.{
        .mode = .walk,
        .seat_eye = m.Vec3.init(0, 1.5, 0),
        .has_bounds = true,
        .bounds_min_x = -1,
        .bounds_max_x = 1,
        .bounds_min_z = -1,
        .bounds_max_z = 1,
    }, true);

    // Without extras, +X is walled at 1.
    const wall = cam.seated_ctrl.clampWalkable(2.5, 0.0);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), wall[0], 1e-5);

    cam.setExtraBounds(&.{.{ .min_x = 0.5, .max_x = 3.0, .min_z = -0.2, .max_z = 0.2 }});
    const inside = cam.seated_ctrl.clampWalkable(2.5, 0.0);
    try std.testing.expectApproxEqAbs(@as(f32, 2.5), inside[0], 1e-5);
    // Off the lane the point snaps to the nearest walkable rectangle (the lane here, not the room).
    const off = cam.seated_ctrl.clampWalkable(2.5, 0.9);
    try std.testing.expectApproxEqAbs(@as(f32, 2.5), off[0], 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 0.2), off[1], 1e-5);
    const near_room = cam.seated_ctrl.clampWalkable(1.2, 0.9);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), near_room[0], 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 0.9), near_room[1], 1e-5);

    // Anchor resets keep the stitched floor.
    cam.resetHome();
    try std.testing.expectEqual(@as(usize, 1), cam.seated_ctrl.extra_count);
}

test "skiff throttle flies the nose and the stick does not" {
    var cam = Camera{};
    cam.setFromSpec(.{
        .mode = .vehicle,
        .seat_eye = m.Vec3.init(0, 2, 0),
        .yaw_deg = 0,
        .pitch_deg = 0,
        .fov_deg = 60,
    }, true);

    var stick = CameraInput{ .move_fwd = 1, .fly_speed = 20 };
    for (0..40) |_| cam.update(&stick, 1.0 / 60.0);
    try std.testing.expect(cam.hull_fwd.y < -0.25);
    try std.testing.expect(cam.airspeed < 0.05);
    try std.testing.expect(cam.attitude().pitch_deg < -12.0);

    var roll = CameraInput{ .move_right = 1, .fly_speed = 20 };
    for (0..30) |_| cam.update(&roll, 1.0 / 60.0);
    try std.testing.expect(cam.attitude().roll_deg > 20.0);
    try std.testing.expect(cam.hull_right.y < -0.2);

    const before = cam.fly_ctrl.pos;
    var throttle = CameraInput{ .move_up = 1, .look_dx = 500, .fly_speed = 22 };
    for (0..50) |_| cam.update(&throttle, 1.0 / 60.0);
    try std.testing.expect(cam.throttle > 0.4);
    try std.testing.expect(cam.airspeed > 2.0);
    try std.testing.expect(@abs(cam.head_yaw) > 0.5);
    const step_from = cam.fly_ctrl.pos;
    const nose = cam.hull_fwd;
    const look = cam.vehicleBasis().fwd;
    cam.update(&.{ .fly_speed = 22 }, 0.05);
    const delta = cam.fly_ctrl.pos.sub(step_from);
    try std.testing.expect(delta.lenSq() > 0.01);
    try std.testing.expect(delta.normalize().dot(nose) > 0.98);
    try std.testing.expect(delta.normalize().dot(look) < 0.85);
    try std.testing.expect(cam.fly_ctrl.pos.sub(before).lenSq() > 0.2);
}

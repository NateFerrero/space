const std = @import("std");
const math = std.math;
const m = @import("math.zig");

pub const CameraMode = enum {
    seated,
    walk,
    orbit,
    fly,

    pub fn label(self: CameraMode) []const u8 {
        return switch (self) {
            .seated => "Seated",
            .walk => "Walk",
            .orbit => "Orbit",
            .fly => "Free Roam",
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

    pub fn viewProj(self: CameraBasis, aspect: f32) m.Mat4 {
        const view = m.Mat4.lookAt(self.pos, self.pos.add(self.fwd), m.Vec3.up);
        const proj = m.Mat4.perspective(self.fov_deg, aspect, 0.06, 160.0);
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
    };
}

/// Maximum number of extra walkable rectangles (opened up by stitched add-on links).
pub const MAX_EXTRA_BOUNDS: usize = 12;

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

        if (self.has_bounds) {
            const c = self.clampWalkable(self.seat_anchor.x + self.scoot_offset.x, self.seat_anchor.z + self.scoot_offset.z);
            self.scoot_offset.x = c[0] - self.seat_anchor.x;
            self.scoot_offset.z = c[1] - self.seat_anchor.z;
            self.scoot_offset.y = m.clamp(self.scoot_offset.y, -0.40, 0.45);
        } else {
            self.scoot_offset.x = m.clamp(self.scoot_offset.x, -1.75, 1.75);
            self.scoot_offset.y = m.clamp(self.scoot_offset.y, -0.55, 0.65);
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

    cur_pose: Pose = .{},
    goal_pose: Pose = .{},

    pub fn modeName(self: *const Camera) []const u8 {
        return self.active_mode.label();
    }

    pub fn primaryGroundedMode(self: *const Camera) CameraMode {
        return if (self.home.mode == .walk) .walk else .seated;
    }

    pub fn setMode(self: *Camera, next_mode: CameraMode) void {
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
            .fly => {
                self.fly_ctrl.enter(from);
            },
        }
    }

    pub fn cycleMode(self: *Camera) void {
        switch (self.active_mode) {
            .seated, .walk => self.setMode(.fly),
            .fly => self.setMode(.orbit),
            .orbit => self.setMode(self.primaryGroundedMode()),
        }
    }

    pub fn setFromSpec(self: *Camera, spec: CameraSpec, instant: bool) void {
        self.home = spec;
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
            .fly => blk: {
                const sp = self.seated_ctrl.currentPose();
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
        self.goal_pose = switch (self.active_mode) {
            .seated, .walk => self.seated_ctrl.update(input, dt),
            .orbit => self.orbit_ctrl.update(input),
            .fly => self.fly_ctrl.update(input, dt),
        };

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
        return poseToBasis(self.cur_pose);
    }
};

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

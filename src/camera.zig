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
    /// Translation controls for the piloted vehicle, separate from W/S/A/D attitude and E/Q throttle.
    strafe_right: f32 = 0,
    strafe_up: f32 = 0,
    boost: bool = false,
    /// One-shot jump request (walk mode).
    jump: bool = false,

    look_dx: f32 = 0,
    look_dy: f32 = 0,
    pan_dx: f32 = 0,
    pan_dy: f32 = 0,
    zoom_delta: f32 = 0,
    /// External vehicle-chase camera is active (allows free orbit with delayed safe-cone return).
    chase_view: bool = false,

    viewport_h: f32 = 800,
    mouse_sens: f32 = 1.0,
    invert_y: bool = false,
    fly_speed: f32 = 2.6,
    /// True while propellant is available and umbilical is disconnected; all main/retro/RCS thrusters require fuel.
    has_fuel: bool = true,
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
        .near = if (far > 1000.0) 0.08 else 0.06,
        .far = @max(far, 1.0),
    };
}

/// Maximum number of extra walkable rectangles (opened up by stitched add-on links & city tiles).
pub const MAX_EXTRA_BOUNDS: usize = 384;
/// Horizontal radius of the player capsule used when walking against floor/doorway edges.
/// Shared Vanguard body dimensions used by the walker footprint and avatar mesh.
pub const PLAYER_EYE_HEIGHT: f32 = 1.58;
pub const PLAYER_STANDING_HEIGHT: f32 = 1.76;
pub const WALKER_BODY_RADIUS: f32 = 0.30;

pub const WalkBounds = struct {
    min_x: f32,
    max_x: f32,
    min_z: f32,
    max_z: f32,
    y0: f32 = 0.0,
    y1: f32 = 0.0,
    ramp_axis: u8 = 0,

    pub fn contains(self: WalkBounds, x: f32, z: f32) bool {
        return x >= self.min_x and x <= self.max_x and z >= self.min_z and z <= self.max_z;
    }

    pub fn containsEps(self: WalkBounds, x: f32, z: f32, eps: f32) bool {
        return x >= self.min_x - eps and x <= self.max_x + eps and z >= self.min_z - eps and z <= self.max_z + eps;
    }

    pub fn clampPointInset(self: WalkBounds, x: f32, z: f32, inset: f32) [2]f32 {
        const half_w = @max(0.0, (self.max_x - self.min_x) * 0.5);
        const half_d = @max(0.0, (self.max_z - self.min_z) * 0.5);
        const ix = @min(inset, half_w);
        const iz = @min(inset, half_d);
        return .{
            m.clamp(x, self.min_x + ix, self.max_x - ix),
            m.clamp(z, self.min_z + iz, self.max_z - iz),
        };
    }

    pub fn clampPoint(self: WalkBounds, x: f32, z: f32) [2]f32 {
        return .{ m.clamp(x, self.min_x, self.max_x), m.clamp(z, self.min_z, self.max_z) };
    }

    pub fn floorAt(self: WalkBounds, x: f32, z: f32) f32 {
        return switch (self.ramp_axis) {
            1 => blk: {
                const span = self.max_x - self.min_x;
                if (@abs(span) < 1e-4) break :blk self.y0;
                const t = m.clamp((x - self.min_x) / span, 0.0, 1.0);
                break :blk m.lerp(self.y0, self.y1, t);
            },
            2 => blk: {
                const span = self.max_z - self.min_z;
                if (@abs(span) < 1e-4) break :blk self.y0;
                const t = m.clamp((z - self.min_z) / span, 0.0, 1.0);
                break :blk m.lerp(self.y0, self.y1, t);
            },
            else => self.y0,
        };
    }
};

pub const WalkClampResult = struct {
    x: f32,
    z: f32,
    floor_y: f32,
};

pub const SeatedController = struct {
    seat_anchor: m.Vec3 = m.Vec3.init(0.0, 1.24, 1.18),
    scoot_offset: m.Vec3 = m.Vec3.zero,
    /// Current floor elevation beneath feet (metres, 0.0 on street/deck level, < 0 underground, > 0 on gantries).
    floor_y: f32 = 0.0,
    yaw: f32 = 0.0,
    pitch: f32 = math.degreesToRadians(-8.0),
    lean: f32 = 0.0, // -0.25 (lean back) .. +0.62 (lean in close to inspect screens)
    base_fov_deg: f32 = 58.0,
    walk_speed: f32 = 1.35,
    /// Vertical hop velocity while walking (m/s).
    vel_y: f32 = 0.0,
    is_falling: bool = false,
    fall_elapsed_sec: f32 = 0.0,
    fall_start_foot_y: f32 = 0.0,
    fall_start_floor: f32 = 0.0,
    fall_stun_sec: f32 = 0.0,
    fall_stun_started: bool = false,
    last_fall_height: f32 = 0.0,
    has_bounds: bool = false,
    bounds_min_x: f32 = -1.75,
    bounds_max_x: f32 = 1.75,
    bounds_min_z: f32 = -0.65,
    bounds_max_z: f32 = 1.65,
    /// Additional walkable rectangles (union with the primary bounds), e.g. a stitched lift car or subway ramp.
    extra_bounds: [MAX_EXTRA_BOUNDS]WalkBounds = undefined,
    extra_count: usize = 0,

    pub fn setFloorElevation(self: *SeatedController, next_floor_y: f32) void {
        const dy = next_floor_y - self.floor_y;
        self.floor_y = next_floor_y;
        self.seat_anchor.y += dy;
    }

    pub fn resetFallState(self: *SeatedController) void {
        self.is_falling = false;
        self.fall_elapsed_sec = 0.0;
        self.fall_start_foot_y = 0.0;
        self.fall_start_floor = self.floor_y;
        self.fall_stun_sec = 0.0;
        self.fall_stun_started = false;
        self.last_fall_height = 0.0;
        self.vel_y = 0.0;
    }

    /// Elevation-aware floor clamp across primary bounds (`y = 0`) and extra walkable rects/ramps.
    pub fn clampWalkableFloor(self: *const SeatedController, x: f32, z: f32, cur_floor_y: f32) WalkClampResult {
        const step_tol: f32 = 1.45;
        const primary = WalkBounds{
            .min_x = self.bounds_min_x,
            .max_x = self.bounds_max_x,
            .min_z = self.bounds_min_z,
            .max_z = self.bounds_max_z,
            .y0 = 0.0,
            .y1 = 0.0,
            .ramp_axis = 0,
        };
        if (self.extra_count == 0) {
            const cp = primary.clampPoint(x, z);
            return .{ .x = cp[0], .z = cp[1], .floor_y = cur_floor_y };
        }

        // 1. Check containing rects within step/ramp tolerance; prefer sloped ramps at transitions, then closest floor_y.
        var found_inside = false;
        var best_fy: f32 = cur_floor_y;
        var best_score: f32 = 1e18;
        if (primary.contains(x, z) and @abs(0.0 - cur_floor_y) <= step_tol) {
            found_inside = true;
            best_fy = 0.0;
            best_score = @abs(0.0 - cur_floor_y) + 0.15;
        }
        for (self.extra_bounds[0..self.extra_count]) |eb| {
            if (!eb.contains(x, z)) continue;
            const fy = eb.floorAt(x, z);
            const dy = @abs(fy - cur_floor_y);
            if (dy > step_tol) continue;
            // Slight preference for active ramps so stepping onto a stairwell smoothly begins descent/ascent.
            const score = dy + (if (eb.ramp_axis != 0) @as(f32, 0.0) else @as(f32, 0.15));
            if (!found_inside or score < best_score) {
                found_inside = true;
                best_fy = fy;
                best_score = score;
            }
        }
        if (found_inside) {
            return .{ .x = x, .z = z, .floor_y = best_fy };
        }

        // 2. Outside containing rects: clamp to nearest elevation-compatible rect.
        var has_compat = false;
        var best_pt: [2]f32 = .{ x, z };
        var best_d: f32 = 1e18;
        var clamp_fy: f32 = cur_floor_y;

        if (@abs(0.0 - cur_floor_y) <= step_tol) {
            best_pt = primary.clampPoint(x, z);
            best_d = (best_pt[0] - x) * (best_pt[0] - x) + (best_pt[1] - z) * (best_pt[1] - z);
            clamp_fy = 0.0;
            has_compat = true;
        }
        for (self.extra_bounds[0..self.extra_count]) |eb| {
            const c = eb.clampPoint(x, z);
            const fy = eb.floorAt(c[0], c[1]);
            if (@abs(fy - cur_floor_y) > step_tol) continue;
            const d = (c[0] - x) * (c[0] - x) + (c[1] - z) * (c[1] - z);
            if (!has_compat or d < best_d) {
                best_pt = c;
                best_d = d;
                clamp_fy = fy;
                has_compat = true;
            }
        }
        if (has_compat) {
            return .{ .x = best_pt[0], .z = best_pt[1], .floor_y = clamp_fy };
        }

        // Fallback when no rect matches cur_floor_y (e.g. initial placement).
        const fb = primary.clampPoint(x, z);
        return .{ .x = fb[0], .z = fb[1], .floor_y = cur_floor_y };
    }

    fn primaryWalkBounds(self: *const SeatedController) WalkBounds {
        return .{
            .min_x = self.bounds_min_x,
            .max_x = self.bounds_max_x,
            .min_z = self.bounds_min_z,
            .max_z = self.bounds_max_z,
            .y0 = 0.0,
            .y1 = 0.0,
            .ramp_axis = 0,
        };
    }

    fn hasFloorAtElevation(self: *const SeatedController, x: f32, z: f32, elevation: f32) bool {
        const eps: f32 = 1e-3;
        if (self.primaryWalkBounds().containsEps(x, z, eps) and @abs(elevation) <= 1.45) return true;
        for (self.extra_bounds[0..self.extra_count]) |rect| {
            if (rect.containsEps(x, z, eps) and @abs(rect.floorAt(x, z) - elevation) <= 1.45) return true;
        }
        return false;
    }

    /// Sweep the player's circular footprint along a movement segment. Testing against the
    /// walkable union keeps adjoining floor patches/open doorways seamless and stops the leading
    /// side of the body at edges such as a closed doorway.
    fn bodyCanMoveBetween(
        self: *const SeatedController,
        from_x: f32,
        from_z: f32,
        to_x: f32,
        to_z: f32,
        elevation: f32,
    ) bool {
        if (!self.hasFloorAtElevation(to_x, to_z, elevation)) {
            // Preserve intentional falls from elevated ledges.
            return self.hasLowerFloorAt(to_x, to_z, elevation) or elevation > 1.5;
        }
        const move_x = to_x - from_x;
        const move_z = to_z - from_z;
        if (move_x * move_x + move_z * move_z < 1e-10) return true;

        for (0..8) |i| {
            const angle = 2.0 * math.pi * @as(f32, @floatFromInt(i)) / 8.0;
            const offset_x = @cos(angle) * WALKER_BODY_RADIUS;
            const offset_z = @sin(angle) * WALKER_BODY_RADIUS;
            // Only test the leading half: an existing spawn right beside a wall may overlap
            // the edge slightly, but walking parallel to it should still be possible.
            if (offset_x * move_x + offset_z * move_z <= 1e-5) continue;
            const had_floor = self.hasFloorAtElevation(from_x + offset_x, from_z + offset_z, elevation);
            const has_floor = self.hasFloorAtElevation(to_x + offset_x, to_z + offset_z, elevation);
            if (had_floor and !has_floor) return false;
        }
        return true;
    }

    fn hasLowerFloorAt(self: *const SeatedController, x: f32, z: f32, elevation: f32) bool {
        const eps: f32 = 1e-3;
        if (self.primaryWalkBounds().containsEps(x, z, eps) and elevation > 1.0) return true;
        for (self.extra_bounds[0..self.extra_count]) |rect| {
            if (rect.containsEps(x, z, eps) and rect.floorAt(x, z) < elevation - 1.0) return true;
        }
        return false;
    }

    fn floorCrossed(self: *const SeatedController, x: f32, z: f32, from_y: f32, to_y: f32) ?f32 {
        const low = @min(from_y, to_y) - 0.01;
        const high = @max(from_y, to_y) + 0.01;
        const eps: f32 = 1e-3;
        var best: ?f32 = null;
        const primary = self.primaryWalkBounds();
        if (primary.containsEps(x, z, eps) and 0.0 >= low and 0.0 <= high) best = 0.0;
        for (self.extra_bounds[0..self.extra_count]) |rect| {
            if (!rect.containsEps(x, z, eps)) continue;
            const floor_y = rect.floorAt(x, z);
            if (floor_y < low or floor_y > high) continue;
            if (best == null or floor_y > best.?) best = floor_y;
        }
        return best;
    }

    fn nearestWalkableFloor(self: *const SeatedController, x: f32, z: f32, max_elevation: f32) ?WalkClampResult {
        const inset: f32 = 0.06;
        var best: ?WalkClampResult = null;
        var best_dist = std.math.inf(f32);
        const primary = self.primaryWalkBounds();
        if (0.0 <= max_elevation and primary.min_x <= primary.max_x and primary.min_z <= primary.max_z) {
            const p = primary.clampPointInset(x, z, inset);
            best = .{ .x = p[0], .z = p[1], .floor_y = 0.0 };
            best_dist = (p[0] - x) * (p[0] - x) + (p[1] - z) * (p[1] - z);
        }
        for (self.extra_bounds[0..self.extra_count]) |rect| {
            const p = rect.clampPointInset(x, z, inset);
            const floor_y = rect.floorAt(p[0], p[1]);
            if (floor_y > max_elevation + 0.01) continue;
            const dist = (p[0] - x) * (p[0] - x) + (p[1] - z) * (p[1] - z);
            if (dist < best_dist) {
                best_dist = dist;
                best = .{ .x = p[0], .z = p[1], .floor_y = floor_y };
            }
        }
        return best;
    }

    /// Clamp a floor position to the walkable union (primary bounds + extra rectangles).
    pub fn clampWalkable(self: *const SeatedController, x: f32, z: f32) [2]f32 {
        const r = self.clampWalkableFloor(x, z, self.floor_y);
        return .{ r.x, r.z };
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
        self.fall_stun_started = false;
        const stunned_at_frame_start = self.fall_stun_sec > 0.0;
        if (stunned_at_frame_start) self.fall_stun_sec = @max(0.0, self.fall_stun_sec - dt);

        self.yaw = wrapPi(self.yaw - input.look_dx * sens);
        self.pitch = m.clamp(self.pitch + input.look_dy * sens * y_sign, -1.32, 1.28);

        // Scroll wheel leans in / zooms smoothly toward whatever screen or shelf you're looking at
        if (@abs(input.zoom_delta) > 1e-5) {
            self.lean = m.clamp(self.lean - input.zoom_delta * 0.09, -0.28, 0.68);
        }

        // Right/middle drag subtly shifts seated head position (lean left/right/up/down); disabled while falling or stunned
        if (!self.is_falling and !stunned_at_frame_start and (@abs(input.pan_dx) > 1e-5 or @abs(input.pan_dy) > 1e-5)) {
            const b = poseToBasis(self.currentPose());
            const px_scale: f32 = 0.0018;
            self.scoot_offset = self.scoot_offset
                .sub(b.right.scale(input.pan_dx * px_scale))
                .add(b.up.scale(input.pan_dy * px_scale));
        }

        // WASD + Q/E moves along a real floor; stepping beyond its edge starts a fall
        // instead of snapping the player back onto the nearest catwalk.
        if (!self.is_falling and !stunned_at_frame_start and self.walk_speed > 0.05 and
            (@abs(input.move_fwd) > 1e-4 or @abs(input.move_right) > 1e-4 or @abs(input.move_up) > 1e-4))
        {
            const sy = @sin(self.yaw);
            const cy = @cos(self.yaw);
            const fwd_xz = m.Vec3.init(-sy, 0, -cy);
            const right_xz = m.Vec3.init(cy, 0, -sy);
            const base_spd = @max(self.walk_speed, 0.25);
            const spd: f32 = (if (input.boost) base_spd * 2.05 else base_spd) * dt;
            const horizontal_move = fwd_xz.scale(input.move_fwd * spd)
                .add(right_xz.scale(input.move_right * spd));
            if (self.has_bounds) {
                const old_x = self.seat_anchor.x + self.scoot_offset.x;
                const old_z = self.seat_anchor.z + self.scoot_offset.z;
                const next_x = old_x + horizontal_move.x;
                const next_z = old_z + horizontal_move.z;
                if (self.bodyCanMoveBetween(old_x, old_z, next_x, next_z, self.floor_y)) {
                    self.scoot_offset.x = next_x - self.seat_anchor.x;
                    self.scoot_offset.z = next_z - self.seat_anchor.z;
                } else {
                    // Resolve each axis separately so the player can slide along a wall or door.
                    var resolved_x = old_x;
                    var resolved_z = old_z;
                    if (self.bodyCanMoveBetween(old_x, old_z, next_x, old_z, self.floor_y)) resolved_x = next_x;
                    if (self.bodyCanMoveBetween(resolved_x, old_z, resolved_x, next_z, self.floor_y)) resolved_z = next_z;
                    self.scoot_offset.x = resolved_x - self.seat_anchor.x;
                    self.scoot_offset.z = resolved_z - self.seat_anchor.z;
                }
                self.scoot_offset.y += input.move_up * spd * 0.55;
            } else {
                self.scoot_offset = self.scoot_offset
                    .add(horizontal_move)
                    .add(m.Vec3.up.scale(input.move_up * spd * 0.55));
            }
        }

        const grounded = !self.is_falling and self.scoot_offset.y <= 0.02 and self.vel_y <= 0.05;
        if (input.jump and grounded and !stunned_at_frame_start and self.walk_speed > 0.05) {
            self.vel_y = 3.35;
        }

        if (self.has_bounds) {
            if (!self.is_falling) {
                const floor_x = self.seat_anchor.x + self.scoot_offset.x;
                const floor_z = self.seat_anchor.z + self.scoot_offset.z;
                const on_floor = self.hasFloorAtElevation(floor_x, floor_z, self.floor_y);
                // Only initiate a fall when walking off an actual elevated ledge or over a lower floor,
                // and NEVER fall through the floor while stunned or against enclosed/ground-level walls.
                const can_fall_off_edge = !on_floor and !stunned_at_frame_start and
                    (self.hasLowerFloorAt(floor_x, floor_z, self.floor_y) or self.floor_y > 1.5);
                if (!can_fall_off_edge) {
                    const c = self.clampWalkableFloor(floor_x, floor_z, self.floor_y);
                    self.scoot_offset.x = c.x - self.seat_anchor.x;
                    self.scoot_offset.z = c.z - self.seat_anchor.z;
                    if (@abs(c.floor_y - self.floor_y) > 1e-5) self.setFloorElevation(c.floor_y);
                } else {
                    self.is_falling = true;
                    self.fall_elapsed_sec = 0.0;
                    self.fall_start_floor = self.floor_y;
                    self.fall_start_foot_y = self.floor_y + self.scoot_offset.y;
                    if (self.vel_y > 0.0) {
                        // Preserve the tail of a jump when the player leaves a ledge.
                    } else {
                        self.vel_y = 0.0;
                    }
                }
            }

            const previous_foot_y = self.floor_y + self.scoot_offset.y;
            if (self.is_falling or self.scoot_offset.y > 0.0 or self.vel_y > 0.0) {
                self.vel_y -= 14.0 * dt;
                self.scoot_offset.y += self.vel_y * dt;
            } else {
                self.scoot_offset.y = 0.0;
                self.vel_y = 0.0;
            }

            if (self.is_falling) {
                self.fall_elapsed_sec += dt;
                const floor_x = self.seat_anchor.x + self.scoot_offset.x;
                const floor_z = self.seat_anchor.z + self.scoot_offset.z;
                const current_foot_y = self.floor_y + self.scoot_offset.y;
                var landing: ?WalkClampResult = null;
                if (self.floorCrossed(floor_x, floor_z, previous_foot_y, current_foot_y)) |land_y| {
                    landing = .{ .x = floor_x, .z = floor_z, .floor_y = land_y };
                } else if ((!self.hasLowerFloorAt(floor_x, floor_z, self.fall_start_floor) and
                    self.fall_start_foot_y - current_foot_y >= 8.0) or self.fall_elapsed_sec >= 9.0)
                {
                    // Some hangar edges open over machinery rather than a walkable
                    // deck. After the fall, the safety catch returns the player to
                    // the nearest safe ledge instead of letting them fall forever.
                    landing = self.nearestWalkableFloor(floor_x, floor_z, self.fall_start_floor);
                }
                if (landing) |surface| {
                    const impact_speed = @abs(self.vel_y);
                    const drop_height = @max(0.0, self.fall_start_foot_y - surface.floor_y);
                    self.last_fall_height = drop_height;
                    self.scoot_offset.x = surface.x - self.seat_anchor.x;
                    self.scoot_offset.z = surface.z - self.seat_anchor.z;
                    self.setFloorElevation(surface.floor_y);
                    self.scoot_offset.y = 0.0;
                    self.vel_y = 0.0;
                    self.is_falling = false;
                    self.fall_elapsed_sec = 0.0;
                    if (drop_height > 4.0 or impact_speed > 8.0) {
                        self.fall_stun_sec = m.clamp(0.7 + impact_speed * 0.09 + @max(drop_height - 4.0, 0.0) * 0.025, 0.9, 3.2);
                        self.fall_stun_started = true;
                    }
                }
            } else {
                self.scoot_offset.y = m.clamp(self.scoot_offset.y, 0.0, 0.95);
            }
        } else {
            if (self.scoot_offset.y > 0.0 or self.vel_y > 0.0) {
                self.vel_y -= 14.0 * dt;
                self.scoot_offset.y += self.vel_y * dt;
                if (self.scoot_offset.y < 0.0) {
                    self.scoot_offset.y = 0.0;
                    self.vel_y = 0.0;
                }
            }
            self.scoot_offset.x = m.clamp(
                self.scoot_offset.x,
                -1.75 + WALKER_BODY_RADIUS,
                1.75 - WALKER_BODY_RADIUS,
            );
            self.scoot_offset.y = m.clamp(self.scoot_offset.y, 0.0, 0.95);
            self.scoot_offset.z = m.clamp(
                self.scoot_offset.z,
                -0.65 + WALKER_BODY_RADIUS,
                1.65 - WALKER_BODY_RADIUS,
            );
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

pub const CraftClass = enum {
    skiff,
    dreadnaught,
};

pub const Camera = struct {
    seated_ctrl: SeatedController = .{},
    orbit_ctrl: OrbitController = .{},
    fly_ctrl: FlyController = .{},

    active_mode: CameraMode = .seated,
    home: CameraSpec = .{},
    craft_class: CraftClass = .skiff,
    /// Boarded in a hangar/apron skiff or staged dreadnaught: look-only cockpit/bridge seat (no walk-away).
    cockpit_locked: bool = false,
    /// Ship attitude. Head look is added on top and never rotates the hull.
    hull_yaw: f32 = 0,
    hull_pitch: f32 = 0,
    /// Body axes. Pitch and roll integrate here so the nose, not the head, is the flight path.
    hull_fwd: m.Vec3 = m.Vec3.init(0, 0, -1),
    hull_right: m.Vec3 = m.Vec3.init(1, 0, 0),
    hull_up: m.Vec3 = m.Vec3.init(0, 1, 0),
    /// -0.45..1.0. E raises it; holding Q lowers to 0, pauses at idle detent, then engages reverse thrusters.
    throttle: f32 = 0,
    /// Seconds Q has been held at the 0.0 idle detent before engaging reverse thrust.
    reverse_hold: f32 = 0,
    /// Metres per second along hull_fwd (negative when reversing).
    airspeed: f32 = 0,
    /// World-space inertial lateral/upward velocity. It persists after releasing
    /// the strafe controls until counter-thrust accelerates it back down.
    strafe_velocity: m.Vec3 = m.Vec3.zero,
    /// View offset from the hull while flying the skiff.
    head_yaw: f32 = 0,
    head_pitch: f32 = 0,
    chase_view_active: bool = false,
    chase_look_idle_sec: f32 = 0.0,
    /// External 3rd-person chase camera distance behind the skiff (metres).
    chase_dist: f32 = 6.2,
    /// Body-frame angular velocities (radians / sec). Attitude changes via real rotational inertia.
    ang_vel_pitch: f32 = 0,
    ang_vel_roll: f32 = 0,
    /// RCS & main/retro thruster chamber levels (0..1). Plumes & sound build BEFORE torque moves the hull!
    rcs_pitch_up: f32 = 0,
    rcs_pitch_dn: f32 = 0,
    rcs_roll_r: f32 = 0,
    rcs_roll_l: f32 = 0,
    main_jet: f32 = 0,
    retro_jet: f32 = 0,
    /// One-frame rising-edge solenoid pop (> 0 when a new RCS thruster cracks open).
    rcs_valve_pop: f32 = 0,

    cur_pose: Pose = .{},
    goal_pose: Pose = .{},

    pub fn modeName(self: *const Camera) []const u8 {
        if (self.cockpit_locked) {
            return if (self.craft_class == .dreadnaught) "Dreadnaught Bridge" else "Skiff Seat";
        }
        if (self.active_mode == .vehicle and self.craft_class == .dreadnaught) return "Dreadnaught";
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
        self.seated_ctrl.resetFallState();
        self.setHullFromEuler(self.seated_ctrl.yaw, 0);
        self.throttle = 0;
        self.reverse_hold = 0;
        self.airspeed = 0;
        self.head_yaw = 0;
        self.head_pitch = 0;
        self.chase_view_active = false;
        self.chase_look_idle_sec = 0.0;
        self.resetThrusters();
        self.goal_pose = self.cockpitPose();
        self.cur_pose = self.goal_pose;
    }

    pub fn resetThrusters(self: *Camera) void {
        self.ang_vel_pitch = 0;
        self.ang_vel_roll = 0;
        self.rcs_pitch_up = 0;
        self.rcs_pitch_dn = 0;
        self.rcs_roll_r = 0;
        self.rcs_roll_l = 0;
        self.main_jet = 0;
        self.retro_jet = 0;
        self.rcs_valve_pop = 0;
        self.strafe_velocity = m.Vec3.zero;
    }

    pub fn rcsTotalLevel(self: *const Camera) f32 {
        return m.clamp(self.rcs_pitch_up + self.rcs_pitch_dn + self.rcs_roll_r + self.rcs_roll_l, 0.0, 1.5);
    }

    /// Full inertial velocity: forward/reverse throttle plus un-damped strafe.
    pub fn velocity(self: *const Camera) m.Vec3 {
        return self.hull_fwd.scale(self.airspeed).add(self.strafe_velocity);
    }

    pub fn mainAudioLevel(self: *const Camera) f32 {
        return m.clamp(@max(self.main_jet, self.retro_jet * 0.85), 0.0, 1.0);
    }

    /// Seamlessly transfer an active skiff flight into a new host scene's coordinate frame
    /// without resetting velocity, throttle, roll, or head look.
    pub fn enterVehicleSeamless(
        self: *Camera,
        spec: CameraSpec,
        pos: m.Vec3,
        fwd: m.Vec3,
        right: m.Vec3,
        up: m.Vec3,
    ) void {
        self.home = spec;
        self.cockpit_locked = false;
        self.active_mode = .vehicle;
        self.hull_fwd = fwd.normalize();
        self.hull_right = right.normalize();
        self.hull_up = up.normalize();
        const att = self.attitude();
        self.hull_yaw = math.degreesToRadians(att.yaw_deg);
        self.hull_pitch = math.degreesToRadians(att.pitch_deg);
        self.fly_ctrl.pos = pos;
        self.fly_ctrl.yaw = self.hull_yaw;
        self.fly_ctrl.pitch = self.hull_pitch;
        self.fly_ctrl.fov_deg = m.clamp(spec.fov_deg, 42.0, 75.0);
        const vb = self.vehicleBasis();
        const look_pitch = std.math.asin(m.clamp(vb.fwd.y, -1.0, 1.0));
        const look_yaw = std.math.atan2(-vb.fwd.x, -vb.fwd.z);
        self.goal_pose = .{
            .pos = vb.pos,
            .target = vb.pos.add(vb.fwd.scale(2.0)),
            .yaw = look_yaw,
            .pitch = look_pitch,
            .distance = 2.0,
            .fov_deg = self.fly_ctrl.fov_deg,
        };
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
        self.craft_class = .skiff;
        self.setFromSpec(self.home, false);
    }

    /// Leave a cockpit/bridge seat directly onto a specific world gantry/platform coordinate and elevation.
    pub fn exitCockpitToPos(self: *Camera, eye: m.Vec3, floor_y: f32, yaw_deg: f32, pitch_deg: f32) void {
        self.cockpit_locked = false;
        self.craft_class = .skiff;
        self.setFromSpec(self.home, true);
        self.seated_ctrl.floor_y = floor_y;
        self.seated_ctrl.seat_anchor = m.Vec3.init(self.home.seat_eye.x, self.home.seat_eye.y + floor_y, self.home.seat_eye.z);
        self.seated_ctrl.scoot_offset = m.Vec3.init(eye.x - self.home.seat_eye.x, 0.0, eye.z - self.home.seat_eye.z);
        self.seated_ctrl.yaw = math.degreesToRadians(yaw_deg);
        self.seated_ctrl.pitch = m.clamp(math.degreesToRadians(pitch_deg), -1.32, 1.28);
        self.goal_pose = self.seated_ctrl.currentPose();
        self.cur_pose = self.goal_pose;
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
                self.reverse_hold = 0;
                self.airspeed = 0;
                self.head_yaw = 0;
                self.head_pitch = 0;
                self.resetThrusters();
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
            if (input.chase_view) {
                self.updateChaseOrbit(input, dt);
                locked_in.look_dx = 0.0;
                locked_in.look_dy = 0.0;
            } else {
                self.chase_view_active = false;
                self.chase_look_idle_sec = 0.0;
            }
            locked_in.move_fwd = 0;
            locked_in.move_right = 0;
            locked_in.move_up = 0;
            locked_in.strafe_right = 0;
            locked_in.strafe_up = 0;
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

    /// Flying the skiff. Mouse looks. W/S/A/D fire RCS attitude thrusters with real rotational inertia;
    /// E/Q control forward/reverse throttle. All thrusters require fuel, and plumes/valves ignite before moving the ship.
    fn updateChaseOrbit(self: *Camera, input: *const CameraInput, dt: f32) void {
        const clamped_dt = m.clamp(dt, 0.001, 0.1);
        const sens = 0.0032 * input.mouse_sens;
        const y_sign: f32 = if (input.invert_y) 1.0 else -1.0;
        const entering_chase = !self.chase_view_active;
        self.chase_view_active = true;
        if (entering_chase) self.chase_look_idle_sec = 0.0;
        self.head_yaw = wrapPi(self.head_yaw - input.look_dx * sens);
        self.head_pitch = m.clamp(self.head_pitch + input.look_dy * sens * y_sign, -1.42, 1.42);

        if (@abs(input.look_dx) > 0.05 or @abs(input.look_dy) > 0.05) {
            self.chase_look_idle_sec = 0.0;
        } else {
            self.chase_look_idle_sec += clamped_dt;
            if (self.chase_look_idle_sec > 15.0) {
                // After a generous free-look pause, ease only the out-of-cone
                // portion back toward the existing safe chaser envelope.
                const fade_in = m.clamp((self.chase_look_idle_sec - 15.0) / 5.0, 0.0, 1.0);
                const k_return = 1.0 - @exp(-0.24 * fade_in * clamped_dt);
                const safe_yaw = m.clamp(self.head_yaw, -1.14, 1.14);
                const safe_pitch = m.clamp(self.head_pitch, -0.325, 0.25);
                self.head_yaw = wrapPi(self.head_yaw + wrapPi(safe_yaw - self.head_yaw) * k_return);
                self.head_pitch = m.lerp(self.head_pitch, safe_pitch, k_return);
            }
        }
    }

    fn updateVehicle(self: *Camera, input: *const CameraInput, dt: f32) Pose {
        const clamped_dt = m.clamp(dt, 0.001, 0.1);
        if (input.chase_view) {
            self.updateChaseOrbit(input, clamped_dt);
        } else {
            const sens = 0.0032 * input.mouse_sens;
            const y_sign: f32 = if (input.invert_y) 1.0 else -1.0;
            self.chase_view_active = false;
            self.chase_look_idle_sec = 0.0;
            self.head_yaw = m.clamp(wrapPi(self.head_yaw - input.look_dx * sens), -1.9, 1.9);
            self.head_pitch = m.clamp(self.head_pitch + input.look_dy * sens * y_sign, -0.65, 0.5);
        }

        if (@abs(input.zoom_delta) > 1e-5) {
            if (self.craft_class == .dreadnaught) {
                self.chase_dist = m.clamp(self.chase_dist + input.zoom_delta * 6.5, 28.0, 195.0);
            } else {
                self.chase_dist = m.clamp(self.chase_dist + input.zoom_delta * 0.55, 3.6, 15.0);
            }
        }

        const k_open = 1.0 - @exp(-28.0 * clamped_dt);
        const k_shut = 1.0 - @exp(-18.0 * clamped_dt);

        // 1. RCS Attitude Thrusters: W pitches nose down, S pitches nose up, D rolls right, A rolls left.
        //    Releasing the stick commands opposing rate-kill counter-thrusters (if fueled) to damp angular momentum.
        var cmd_pitch: f32 = 0.0;
        var cmd_roll: f32 = 0.0;
        if (input.has_fuel) {
            const stick_pitch = -input.move_fwd;
            const stick_roll = input.move_right;
            if (@abs(stick_pitch) > 0.05) {
                cmd_pitch = m.clamp(stick_pitch, -1.0, 1.0);
            } else if (@abs(self.ang_vel_pitch) > 0.035) {
                const sign_p: f32 = if (self.ang_vel_pitch > 0.0) -1.0 else 1.0;
                cmd_pitch = sign_p * m.clamp(0.66 + @abs(self.ang_vel_pitch), 0.66, 1.0);
            } else {
                self.ang_vel_pitch = 0.0;
            }
            if (@abs(stick_roll) > 0.05) {
                cmd_roll = m.clamp(stick_roll, -1.0, 1.0);
            } else if (@abs(self.ang_vel_roll) > 0.04) {
                const sign_r: f32 = if (self.ang_vel_roll > 0.0) -1.0 else 1.0;
                cmd_roll = sign_r * m.clamp(0.66 + @abs(self.ang_vel_roll), 0.66, 1.0);
            } else {
                self.ang_vel_roll = 0.0;
            }
        }

        const want_p_up = @max(cmd_pitch, 0.0);
        const want_p_dn = @max(-cmd_pitch, 0.0);
        const want_r_r = @max(cmd_roll, 0.0);
        const want_r_l = @max(-cmd_roll, 0.0);

        var pop: f32 = 0.0;
        if (want_p_up > 0.25 and self.rcs_pitch_up < 0.08) pop = @max(pop, want_p_up);
        if (want_p_dn > 0.25 and self.rcs_pitch_dn < 0.08) pop = @max(pop, want_p_dn);
        if (want_r_r > 0.25 and self.rcs_roll_r < 0.08) pop = @max(pop, want_r_r);
        if (want_r_l > 0.25 and self.rcs_roll_l < 0.08) pop = @max(pop, want_r_l);
        self.rcs_valve_pop = pop;

        self.rcs_pitch_up = m.lerp(self.rcs_pitch_up, want_p_up, if (want_p_up > self.rcs_pitch_up) k_open else k_shut);
        self.rcs_pitch_dn = m.lerp(self.rcs_pitch_dn, want_p_dn, if (want_p_dn > self.rcs_pitch_dn) k_open else k_shut);
        self.rcs_roll_r = m.lerp(self.rcs_roll_r, want_r_r, if (want_r_r > self.rcs_roll_r) k_open else k_shut);
        self.rcs_roll_l = m.lerp(self.rcs_roll_l, want_r_l, if (want_r_l > self.rcs_roll_l) k_open else k_shut);

        // Chamber ignition threshold (0.42): plume & valve hiss appear BEFORE torque accelerates the hull!
        if (input.has_fuel) {
            const net_pitch_thrust = m.smoothstep(0.42, 0.64, self.rcs_pitch_up) - m.smoothstep(0.42, 0.64, self.rcs_pitch_dn);
            const net_roll_thrust = m.smoothstep(0.42, 0.64, self.rcs_roll_r) - m.smoothstep(0.42, 0.64, self.rcs_roll_l);
            const p_acc: f32 = if (self.craft_class == .dreadnaught) 0.72 else 2.85;
            const p_max: f32 = if (self.craft_class == .dreadnaught) 0.52 else 1.25;
            const r_acc: f32 = if (self.craft_class == .dreadnaught) 0.95 else 4.20;
            const r_max: f32 = if (self.craft_class == .dreadnaught) 0.68 else 1.85;
            self.ang_vel_pitch = m.clamp(self.ang_vel_pitch + net_pitch_thrust * p_acc * clamped_dt, -p_max, p_max);
            self.ang_vel_roll = m.clamp(self.ang_vel_roll + net_roll_thrust * r_acc * clamped_dt, -r_max, r_max);
        }
        self.rotateHull(self.ang_vel_pitch * clamped_dt, self.ang_vel_roll * clamped_dt);

        // 2. Main & Reverse Thrusters: E raises throttle; holding Q pauses at 0.0 idle detent then engages reverse (-0.45..0).
        if (input.move_up > 1e-4) {
            self.reverse_hold = 0;
            const rate: f32 = if (self.throttle < 0.0) 0.85 else 0.55;
            self.throttle = m.clamp(self.throttle + input.move_up * rate * clamped_dt, -0.45, 1.0);
        } else if (input.move_up < -1e-4) {
            if (self.throttle > 0.002) {
                self.throttle = @max(0.0, self.throttle + input.move_up * 0.65 * clamped_dt);
                self.reverse_hold = 0;
            } else if (self.throttle > -0.002) {
                self.throttle = 0.0;
                self.reverse_hold += (-input.move_up) * clamped_dt;
                if (self.reverse_hold >= 0.35) {
                    const over = @min(self.reverse_hold - 0.35, clamped_dt);
                    self.throttle = m.clamp(input.move_up * 0.45 * over, -0.45, 0.0);
                }
            } else {
                self.throttle = m.clamp(self.throttle + input.move_up * 0.45 * clamped_dt, -0.45, 0.0);
            }
        } else {
            if (self.throttle >= -0.002) self.reverse_hold = 0;
        }

        if (input.has_fuel) {
            const boost: f32 = if (input.boost) 2.4 else 1.0;
            const target = self.throttle * input.fly_speed * self.fly_ctrl.speed_mult * boost;
            const spd_err = target - self.airspeed;
            const want_main: f32 = if (self.throttle > 0.01)
                m.clamp(0.28 + 0.72 * self.throttle * (if (input.boost) @as(f32, 1.0) else 0.85), 0.28, 1.0)
            else if (spd_err > 0.35)
                m.clamp(0.28 + spd_err / 16.0, 0.28, 0.72)
            else
                0.0;
            const want_retro: f32 = if (self.throttle < -0.01)
                m.clamp(0.28 + (-self.throttle) * 1.6, 0.28, 1.0)
            else if (spd_err < -0.35)
                m.clamp(0.28 + (-spd_err) / 16.0, 0.28, 0.78)
            else
                0.0;

            self.main_jet = m.lerp(self.main_jet, want_main, if (want_main > self.main_jet) k_open else k_shut);
            self.retro_jet = m.lerp(self.retro_jet, want_retro, if (want_retro > self.retro_jet) k_open else k_shut);

            const jet_ready = @max(m.smoothstep(0.12, 0.26, self.main_jet), m.smoothstep(0.12, 0.26, self.retro_jet));
            const mass_scale: f32 = if (self.craft_class == .dreadnaught) 0.52 else 1.0;
            const accel_rate = if (@abs(spd_err) < 0.4 and @abs(self.throttle) < 0.01) @as(f32, 3.0 * mass_scale) else (2.2 * mass_scale * jet_ready);
            const k = 1.0 - @exp(-accel_rate * clamped_dt);
            self.airspeed = m.lerp(self.airspeed, target, k);
        } else {
            // Out of fuel: jets flame out and ship coasts on existing linear & angular momentum!
            self.main_jet = m.lerp(self.main_jet, 0.0, k_shut);
            self.retro_jet = m.lerp(self.retro_jet, 0.0, k_shut);
        }
        self.fly_ctrl.pos = self.fly_ctrl.pos.add(self.hull_fwd.scale(self.airspeed * clamped_dt));
        if (input.has_fuel) {
            // Strafe is thrust, not a velocity command: pressing it adds local
            // acceleration. Releasing it applies no hidden braking force.
            const strafe_accel: f32 = if (self.craft_class == .dreadnaught) 0.70 else 2.8;
            self.strafe_velocity = self.strafe_velocity
                .add(self.hull_right.scale(input.strafe_right * strafe_accel * clamped_dt))
                .add(self.hull_up.scale(input.strafe_up * strafe_accel * clamped_dt));
        }
        self.fly_ctrl.pos = self.fly_ctrl.pos
            .add(self.strafe_velocity.scale(clamped_dt));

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
            .near = if (far > 1000.0) 0.08 else 0.06,
            .far = far,
        };
    }

    /// External 3rd-person chaser basis behind and above the skiff, banking with hull attitude.
    pub fn vehicleChaseBasis(self: *const Camera, max_dist: f32) CameraBasis {
        const ship_pos = if (self.active_mode == .vehicle) self.fly_ctrl.pos else self.seated_ctrl.seat_anchor;
        const hy = if (self.chase_view_active)
            self.head_yaw
        else if (self.active_mode == .vehicle)
            self.head_yaw * 0.60
        else
            wrapPi(self.seated_ctrl.yaw - self.hull_yaw) * 0.60;
        const hp = if (self.chase_view_active)
            self.head_pitch
        else if (self.active_mode == .vehicle)
            self.head_pitch * 0.50
        else
            (self.seated_ctrl.pitch + 0.14) * 0.50;
        const cy = @cos(hy);
        const sy = @sin(hy);
        const cp = @cos(hp);
        const sp = @sin(hp);
        var orbit_dir = self.hull_fwd.scale(cy * cp).sub(self.hull_right.scale(sy * cp)).add(self.hull_up.scale(sp));
        if (orbit_dir.lenSq() < 1e-8) orbit_dir = self.hull_fwd else orbit_dir = orbit_dir.normalize();

        const dist = @min(self.chase_dist, @max(max_dist, 2.8));
        const lift_h = if (self.craft_class == .dreadnaught)
            (7.5 + 0.14 * dist)
        else
            (1.05 + 0.06 * dist);
        const eye = ship_pos.sub(orbit_dir.scale(dist)).add(self.hull_up.scale(lift_h));
        const focus = if (self.craft_class == .dreadnaught)
            ship_pos.add(self.hull_fwd.scale(16.0)).add(self.hull_up.scale(2.5))
        else
            ship_pos.add(self.hull_fwd.scale(1.8)).add(self.hull_up.scale(0.12));
        var look = focus.sub(eye);
        if (look.lenSq() < 1e-8) look = self.hull_fwd else look = look.normalize();
        const up_ref = if (@abs(look.dot(self.hull_up)) > 0.98) self.hull_fwd else self.hull_up;
        const right = look.cross(up_ref).normalize();
        const up = right.cross(look).normalize();
        const far = @max(self.home.far, 1.0);
        const fov = if (self.active_mode == .vehicle) self.fly_ctrl.fov_deg else self.seated_ctrl.base_fov_deg;
        return .{
            .pos = eye,
            .right = right,
            .up = up,
            .fwd = look,
            .fov_deg = fov,
            .fov_tan = @tan(math.degreesToRadians(fov) * 0.5),
            .near = if (far > 1000.0) 0.08 else 0.06,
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

test "walking footprint stops at a doorway gap with body clearance" {
    var walk = SeatedController{
        .seat_anchor = m.Vec3.init(-0.55, 1.58, 0.0),
        .yaw = -math.pi / 2.0,
        .walk_speed = 2.5,
        .has_bounds = true,
        .bounds_min_x = -1.0,
        .bounds_max_x = 0.0,
        .bounds_min_z = -0.6,
        .bounds_max_z = 0.6,
        .extra_count = 1,
    };
    // The second floor patch represents the other side of a closed doorway.
    walk.extra_bounds[0] = .{
        .min_x = 0.50,
        .max_x = 1.50,
        .min_z = -0.6,
        .max_z = 0.6,
    };

    for (0..40) |_| _ = walk.update(&.{ .move_fwd = 1.0 }, 0.05);
    const x = walk.seat_anchor.x + walk.scoot_offset.x;
    try std.testing.expect(x < -0.10);
    try std.testing.expect(x > -0.40);
}

test "full-width lift sill connects the bulkhead approach to the elevator car" {
    const approach_and_car = [_]WalkBounds{
        .{ .min_x = 1.55, .max_x = 3.60, .min_z = -2.76, .max_z = -1.44 },
        .{ .min_x = 3.54, .max_x = 5.19, .min_z = -2.76, .max_z = -1.44 },
    };
    for ([_]f32{ -2.72, -1.48 }) |edge_z| {
        var walk = SeatedController{
            .seat_anchor = m.Vec3.init(1.72, 1.58, edge_z),
            .yaw = -math.pi / 2.0,
            .walk_speed = 2.5,
            .has_bounds = true,
            .bounds_min_x = -1.85,
            .bounds_max_x = 1.75,
            .bounds_min_z = -2.45,
            .bounds_max_z = 2.65,
            .extra_count = approach_and_car.len,
        };
        @memcpy(walk.extra_bounds[0..approach_and_car.len], &approach_and_car);
        for (0..20) |_| _ = walk.update(&.{ .move_fwd = 1.0 }, 0.05);
        try std.testing.expect(!walk.is_falling);
        try std.testing.expect(walk.seat_anchor.x + walk.scoot_offset.x > 3.5);
    }
}

test "south Grand Souk ramp joins the street-level tile sidewalk" {
    var walk = SeatedController{
        .seat_anchor = m.Vec3.init(-13.2, -6.42, 168.5),
        .floor_y = -8.0,
        .yaw = math.pi,
        .walk_speed = 3.6,
        .has_bounds = true,
        .bounds_min_x = -26.5,
        .bounds_max_x = 26.5,
        .bounds_min_z = -26.5,
        .bounds_max_z = 26.5,
        .extra_count = 3,
    };
    walk.extra_bounds[0] = .{
        .min_x = -17.0,
        .max_x = -11.2,
        .min_z = 155.5,
        .max_z = 181.5,
        .y0 = -8.0,
    };
    walk.extra_bounds[1] = .{
        .min_x = -15.1,
        .max_x = -11.3,
        .min_z = 181.0,
        .max_z = 193.2,
        .y0 = -8.0,
        .y1 = 0.0,
        .ramp_axis = 2,
    };
    walk.extra_bounds[2] = .{
        .min_x = -15.4,
        .max_x = -11.0,
        .min_z = 179.2,
        .max_z = 200.0,
        .y0 = 0.0,
    };

    for (0..160) |_| _ = walk.update(&.{ .move_fwd = 1.0 }, 0.05);
    try std.testing.expect(!walk.is_falling);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), walk.floor_y, 1e-3);
    try std.testing.expect(walk.seat_anchor.z + walk.scoot_offset.z > 193.2);
}

test "walking off a catwalk falls, stuns briefly, then resumes movement" {
    var walk = SeatedController{
        .seat_anchor = m.Vec3.init(0.9, 17.58, 0.0),
        .floor_y = 16.0,
        .yaw = 0.0,
        .pitch = 0.0,
        .walk_speed = 1.35,
        .has_bounds = true,
        .bounds_min_x = -3.0,
        .bounds_max_x = 3.0,
        .bounds_min_z = -3.0,
        .bounds_max_z = 3.0,
        .extra_count = 1,
    };
    walk.extra_bounds[0] = .{
        .min_x = -1.0,
        .max_x = 1.0,
        .min_z = -1.0,
        .max_z = 1.0,
        .y0 = 16.0,
        .y1 = 16.0,
        .ramp_axis = 0,
    };

    const step_off = CameraInput{ .move_right = 1.0 };
    _ = walk.update(&step_off, 0.1);
    try std.testing.expect(walk.is_falling);

    var landed = false;
    for (0..100) |_| {
        _ = walk.update(&.{}, 0.1);
        if (!walk.is_falling) {
            landed = true;
            break;
        }
    }
    try std.testing.expect(landed);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), walk.floor_y, 1e-4);
    try std.testing.expect(walk.fall_stun_sec > 0.0);
    try std.testing.expect(walk.fall_stun_started);

    const recovered_x = walk.seat_anchor.x + walk.scoot_offset.x;
    const walk_input = CameraInput{ .move_right = 1.0 };
    while (walk.fall_stun_sec > 0.0) {
        _ = walk.update(&walk_input, 0.1);
        try std.testing.expectApproxEqAbs(recovered_x, walk.seat_anchor.x + walk.scoot_offset.x, 1e-4);
    }
    _ = walk.update(&walk_input, 0.1);
    try std.testing.expect(walk.seat_anchor.x + walk.scoot_offset.x > recovered_x);
}

test "ground/underground walls clamp cleanly and stun never re-triggers falling through floor" {
    // 1. Underground room/platform at y = -8.0 with no lower floor below: walking into walls never falls.
    var under = SeatedController{
        .seat_anchor = m.Vec3.init(16.0, -6.42, -25.2),
        .floor_y = -8.0,
        .yaw = 0.0,
        .walk_speed = 3.6,
        .has_bounds = true,
        .bounds_min_x = 10.0,
        .bounds_max_x = 22.0,
        .bounds_min_z = -26.45,
        .bounds_max_z = -23.95,
    };
    const push_wall = CameraInput{ .move_fwd = 1.0, .pan_dx = 40.0, .pan_dy = -40.0 };
    for (0..40) |_| {
        _ = under.update(&push_wall, 0.05);
        try std.testing.expect(!under.is_falling);
        try std.testing.expectApproxEqAbs(@as(f32, -8.0), under.floor_y, 1e-4);
    }

    // 2. Elevated ledge over open void: safety catch returns player to ledge with stun,
    //    and subsequent stunned frames (even with pan input) NEVER fall through the floor again.
    var high = SeatedController{
        .seat_anchor = m.Vec3.init(0.95, 17.58, 0.0),
        .floor_y = 16.0,
        .yaw = 0.0,
        .walk_speed = 2.0,
        .has_bounds = true,
        .bounds_min_x = -20.0,
        .bounds_max_x = -15.0, // no primary floor under x = 1.0
        .bounds_min_z = -5.0,
        .bounds_max_z = 5.0,
        .extra_count = 1,
    };
    high.extra_bounds[0] = .{ .min_x = -1.0, .max_x = 1.0, .min_z = -1.0, .max_z = 1.0, .y0 = 16.0, .y1 = 16.0 };

    _ = high.update(&.{ .move_right = 1.0 }, 0.1);
    try std.testing.expect(high.is_falling);

    var caught = false;
    for (0..120) |_| {
        _ = high.update(&.{}, 0.05);
        if (!high.is_falling) {
            caught = true;
            break;
        }
    }
    try std.testing.expect(caught);
    try std.testing.expect(high.fall_stun_sec > 0.0);

    // Stay stunned with adversarial pan & movement inputs: must NEVER fall through the floor!
    const stun_frames_input = CameraInput{ .move_right = 1.0, .pan_dx = -120.0, .pan_dy = -120.0 };
    while (high.fall_stun_sec > 0.0) {
        _ = high.update(&stun_frames_input, 0.05);
        try std.testing.expect(!high.is_falling);
        try std.testing.expectApproxEqAbs(@as(f32, 16.0), high.floor_y, 1e-4);
    }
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

test "vehicle strafe accelerates under thrust and coasts until counter-thrust" {
    var cam = Camera{};
    cam.setFromSpec(.{
        .mode = .vehicle,
        .seat_eye = m.Vec3.init(0, 2, 0),
        .yaw_deg = 0,
        .pitch_deg = 0,
        .fov_deg = 60,
    }, true);

    const thrust_right = CameraInput{ .strafe_right = 1.0, .fly_speed = 28.0 };
    for (0..30) |_| cam.update(&thrust_right, 0.05);
    const speed_after_burn = cam.strafe_velocity.len();
    try std.testing.expect(speed_after_burn > 3.0);

    const coast_start = cam.fly_ctrl.pos;
    const inertial_speed = cam.strafe_velocity.len();
    for (0..10) |_| cam.update(&.{ .fly_speed = 28.0 }, 0.05);
    try std.testing.expect(cam.strafe_velocity.len() > inertial_speed - 1e-4);
    try std.testing.expect(cam.fly_ctrl.pos.x > coast_start.x + 1.0);

    const counter = CameraInput{ .strafe_right = -1.0, .fly_speed = 28.0 };
    for (0..30) |_| cam.update(&counter, 0.05);
    try std.testing.expect(@abs(cam.strafe_velocity.x) < 0.2);
}

test "skiff reverse detent pauses at idle then fires retro-thrusters on hold Q" {
    var cam = Camera{};
    cam.setFromSpec(.{
        .mode = .vehicle,
        .seat_eye = m.Vec3.init(0, 2, 0),
        .yaw_deg = 0,
        .pitch_deg = 0,
        .fov_deg = 60,
        .far = 6000.0,
    }, true);

    // Near clip stays <= 0.08 even with space far plane so cockpit gauges are never sliced.
    try std.testing.expect(cam.vehicleBasis().near <= 0.085);

    // Throttle up slightly, then hold Q briefly: stops cleanly at 0.0 idle detent.
    cam.throttle = 0.12;
    const hold_q = CameraInput{ .move_up = -1.0, .fly_speed = 24.0 };
    for (0..18) |_| cam.update(&hold_q, 1.0 / 60.0); // 0.30s total: reaches 0 in ~0.18s, holds 0.12s < 0.35s
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), cam.throttle, 1e-4);

    // Keep holding Q past 0.35s detent -> retro-thrusters engage (negative throttle & backing up along +Z).
    for (0..65) |_| cam.update(&hold_q, 1.0 / 60.0);
    try std.testing.expect(cam.throttle < -0.20);
    try std.testing.expect(cam.airspeed < -2.0);
    try std.testing.expect(cam.fly_ctrl.pos.z > 0.5);

    // Chase camera sits behind (+Z) and above (+Y) the skiff, looking forward (-Z).
    const chase = cam.vehicleChaseBasis(10.0);
    try std.testing.expect(chase.pos.z > cam.fly_ctrl.pos.z + 4.0);
    try std.testing.expect(chase.pos.y > cam.fly_ctrl.pos.y + 0.8);
    try std.testing.expect(chase.fwd.z < -0.8);
}

test "skiff RCS thrusters ignite before moving hull, carry angular momentum, counter-burn, and require fuel" {
    var cam = Camera{};
    cam.setFromSpec(.{
        .mode = .vehicle,
        .seat_eye = m.Vec3.init(0, 2, 0),
        .yaw_deg = 0,
        .pitch_deg = 0,
        .fov_deg = 60,
    }, true);

    // 1. Frame 1 of pressing W: RCS plume & valve pop trigger BEFORE hull moves at all!
    const pitch_dn = CameraInput{ .move_fwd = 1.0, .fly_speed = 24.0, .has_fuel = true };
    cam.update(&pitch_dn, 1.0 / 60.0);
    try std.testing.expect(cam.rcs_valve_pop > 0.8);
    try std.testing.expect(cam.rcs_pitch_dn > 0.30);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), cam.attitude().pitch_deg, 1e-4);

    // 2. Sustained burn builds real angular velocity & pitch angle.
    for (0..30) |_| cam.update(&pitch_dn, 1.0 / 60.0);
    try std.testing.expect(cam.ang_vel_pitch < -0.6);
    const pitch_at_release = cam.attitude().pitch_deg;
    try std.testing.expect(pitch_at_release < -10.0);

    // 3. Releasing stick does NOT freeze rotation instantaneously — hull coasts while opposing RCS fires to arrest spin!
    const coast = CameraInput{ .fly_speed = 24.0, .has_fuel = true };
    for (0..3) |_| cam.update(&coast, 1.0 / 60.0);
    try std.testing.expect(cam.attitude().pitch_deg < pitch_at_release - 1.0); // still rotating via momentum!
    try std.testing.expect(cam.rcs_pitch_up > 0.35); // opposing nose-up counter-thruster visibly firing!

    // Wait for counter-burn to arrest spin back to 0 angular velocity
    for (0..45) |_| cam.update(&coast, 1.0 / 60.0);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), cam.ang_vel_pitch, 0.03);

    // 4. Dry fuel tank (`has_fuel = false`): pressing stick cannot fire RCS or rotate hull, and existing spin coasts forever!
    const dry_roll = CameraInput{ .move_right = 1.0, .fly_speed = 24.0, .has_fuel = false };
    const dry_roll_before = cam.attitude().roll_deg;
    for (0..30) |_| cam.update(&dry_roll, 1.0 / 60.0);
    try std.testing.expect(cam.rcs_roll_r < 0.02);
    try std.testing.expectApproxEqAbs(dry_roll_before, cam.attitude().roll_deg, 1e-4);
}

test "multi-elevation walkable ramps descend to underground subway without snapping back to street" {
    var cam = Camera{};
    cam.setFromSpec(.{
        .mode = .walk,
        .seat_eye = m.Vec3.init(0, 1.58, 0),
        .walk_speed = 4.0,
        .has_bounds = true,
        .bounds_min_x = -10.0,
        .bounds_max_x = 10.0,
        .bounds_min_z = -5.0,
        .bounds_max_z = 5.0,
    }, true);

    cam.setExtraBounds(&.{
        // Stairwell ramp along Z: z = 5..17 descends from y = 0.0 to y = -8.0
        .{ .min_x = -2.0, .max_x = 2.0, .min_z = 5.0, .max_z = 17.0, .y0 = 0.0, .y1 = -8.0, .ramp_axis = 2 },
        // Underground subway platform at y = -8.0 running right back under the street (z = -20..20)!
        .{ .min_x = -6.0, .max_x = 6.0, .min_z = -20.0, .max_z = 22.0, .y0 = -8.0, .y1 = -8.0, .ramp_axis = 0 },
    });

    // At z = 0 on the street, player stays at floor_y = 0 (does NOT drop to -8.0 tunnel underneath!).
    const r_street = cam.seated_ctrl.clampWalkableFloor(0.0, 0.0, cam.seated_ctrl.floor_y);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), r_street.floor_y, 1e-4);

    // Turn South (yaw = 180 -> +Z) and walk down the ramp to the platform, then turn North back under the street.
    cam.seated_ctrl.yaw = math.pi;
    const fwd = CameraInput{ .move_fwd = 1.0 };
    for (0..100) |_| cam.update(&fwd, 0.05);
    try std.testing.expectApproxEqAbs(@as(f32, -8.0), cam.seated_ctrl.floor_y, 1e-3);
    try std.testing.expectApproxEqAbs(@as(f32, 1.58 - 8.0), cam.seated_ctrl.seat_anchor.y, 1e-3);

    // Step onto the underground platform beside the stairwell (x = 4.0) and walk North under z = 0: stays at -8.0!
    cam.seated_ctrl.scoot_offset.x = 4.0;
    cam.seated_ctrl.yaw = 0.0;
    for (0..120) |_| cam.update(&fwd, 0.05);
    const cur_z = cam.seated_ctrl.seat_anchor.z + cam.seated_ctrl.scoot_offset.z;
    try std.testing.expect(cur_z < 2.0);
    try std.testing.expectApproxEqAbs(@as(f32, -8.0), cam.seated_ctrl.floor_y, 1e-3);
}

test "dreadnaught craft class applies heavy capital inertia" {
    var skiff = Camera{};
    skiff.setFromSpec(.{ .mode = .vehicle, .seat_eye = m.Vec3.init(0, 2, 0) }, true);
    skiff.craft_class = .skiff;

    var dread = Camera{};
    dread.setFromSpec(.{ .mode = .vehicle, .seat_eye = m.Vec3.init(0, 14.8, 0) }, true);
    dread.craft_class = .dreadnaught;
    dread.chase_dist = 96.0;

    const inp = CameraInput{ .move_fwd = 1.0, .move_up = 1.0, .fly_speed = 32.0, .has_fuel = true };
    for (0..30) |_| {
        skiff.update(&inp, 1.0 / 60.0);
        dread.update(&inp, 1.0 / 60.0);
    }
    try std.testing.expect(@abs(dread.ang_vel_pitch) < @abs(skiff.ang_vel_pitch) * 0.45);
    try std.testing.expect(dread.airspeed > 0.2 and dread.airspeed < skiff.airspeed);
    try std.testing.expect(dread.vehicleChaseBasis(200.0).pos.z > 80.0);
}

test "vehicle chaser allows free orbit and slowly returns to the safe cone after idle" {
    for ([_]CraftClass{ .skiff, .dreadnaught }) |craft_class| {
        var cam = Camera{};
        cam.active_mode = .vehicle;
        cam.craft_class = craft_class;
        cam.chase_dist = if (craft_class == .dreadnaught) 96.0 else 8.0;

        const look_behind = CameraInput{ .look_dx = -625.0, .chase_view = true };
        _ = cam.update(&look_behind, 0.1);
        const free_yaw = cam.head_yaw;
        try std.testing.expect(free_yaw > 1.9);

        const idle = CameraInput{ .chase_view = true };
        for (0..149) |_| _ = cam.update(&idle, 0.1);
        try std.testing.expectApproxEqAbs(free_yaw, cam.head_yaw, 1e-4);

        for (0..400) |_| _ = cam.update(&idle, 0.1);
        try std.testing.expect(cam.head_yaw <= 1.15 and cam.head_yaw >= 1.13);

        _ = cam.update(&.{ .look_dx = -100.0, .chase_view = true }, 0.1);
        try std.testing.expect(cam.head_yaw > 1.4);

        var docked = Camera{};
        docked.active_mode = .seated;
        docked.cockpit_locked = true;
        docked.craft_class = craft_class;
        docked.seated_ctrl.seat_anchor = m.Vec3.init(0.0, 1.58, 0.0);
        _ = docked.update(&look_behind, 0.1);
        try std.testing.expect(docked.chase_view_active);
        try std.testing.expect(docked.head_yaw > 1.9);
        for (0..149) |_| _ = docked.update(&idle, 0.1);
        try std.testing.expectApproxEqAbs(@as(f32, 2.0), docked.head_yaw, 1e-4);
        for (0..400) |_| _ = docked.update(&idle, 0.1);
        try std.testing.expect(docked.head_yaw <= 1.15 and docked.head_yaw >= 1.13);
    }
}

//! Player view settings, third-person chase, and the Vanguard pilot body model.

const std = @import("std");
const m = @import("math.zig");
const cam_mod = @import("camera.zig");
const mesh_gen = @import("scene/mesh_gen.zig");
const eval = @import("scene/evaluator.zig");

pub const ViewMode = enum {
    first_person,
    third_person,

    pub fn label(self: ViewMode) []const u8 {
        return switch (self) {
            .first_person => "First Person",
            .third_person => "Third Person",
        };
    }
};

pub const BodyPose = enum(u8) {
    standing,
    sitting,
    lying,
};

pub const DrawStyle = enum(u8) {
    full,
    first_person,
};

pub const AVATAR_MAT_COUNT: usize = 16;

pub const Settings = struct {
    view: ViewMode = .first_person,
    mouse_sens: f32 = 1.0,
    invert_y: bool = false,
    fov_deg: f32 = 58.0,

    pub fn applyToInput(self: Settings, input: *cam_mod.CameraInput) void {
        input.mouse_sens = self.mouse_sens;
        input.invert_y = self.invert_y;
    }
};

/// Eye position for rendering: first-person is the pose; third-person pulls back along look.
/// `force_first` keeps cockpit / vehicle cameras inside the craft.
pub fn renderEye(settings: Settings, pose: cam_mod.Pose, force_first: bool) struct { eye: m.Vec3, target: m.Vec3 } {
    const fwd = cam_mod.lookForward(pose.yaw, pose.pitch);
    if (force_first or settings.view == .first_person) {
        return .{ .eye = pose.pos, .target = pose.pos.add(fwd.scale(1.5)) };
    }
    const back = fwd.scale(-2.55).add(m.Vec3.up.scale(0.85));
    const eye = pose.pos.add(back);
    return .{ .eye = eye, .target = pose.pos.add(m.Vec3.up.scale(0.55)) };
}

pub fn shouldDrawAvatar(settings: Settings, force_first: bool) bool {
    return settings.view == .third_person and !force_first;
}

/// Feet / root of the avatar under the camera eye.
pub fn feetPos(pose: cam_mod.Pose) m.Vec3 {
    return m.Vec3.init(pose.pos.x, pose.pos.y - cam_mod.PLAYER_EYE_HEIGHT, pose.pos.z);
}

/// World matrix placing the avatar at the player's feet, yaw-aligned with look (flattened).
pub fn worldMatrix(pose: cam_mod.Pose) m.Mat4 {
    return worldMatrixAnimated(pose, 0.0, 0.0);
}

/// Standing-body convenience wrapper with eased walk bob/sway.
pub fn worldMatrixAnimated(pose: cam_mod.Pose, walk_phase: f32, walk_amount: f32) m.Mat4 {
    const feet = feetPos(pose);
    // Face the look direction on XZ (yaw 0 looks -Z).
    const yaw_deg = std.math.radiansToDegrees(pose.yaw);
    return worldMatrixForBody(feet, yaw_deg, .standing, walk_phase, walk_amount);
}

/// Place the Vanguard suit by its feet, independent of the camera's eye height.
pub fn worldMatrixForBody(
    feet: m.Vec3,
    yaw_deg: f32,
    body_pose: BodyPose,
    walk_phase: f32,
    walk_amount: f32,
) m.Mat4 {
    const amount = m.clamp(walk_amount, 0.0, 1.0);
    const bob = @sin(walk_phase * 2.0) * 0.025 * amount;
    const sway = @sin(walk_phase) * 1.8 * amount;
    const rot = if (body_pose == .lying)
        m.Vec3.init(90.0, yaw_deg, 0.0)
    else
        m.Vec3.init(0.0, yaw_deg, 0.0);
    const base = m.Mat4.fromTRS(feet, rot, m.Vec3.one);
    const anim = m.Mat4.fromTRS(m.Vec3.init(0.0, bob, 0.0), m.Vec3.init(0.0, 0.0, sway), m.Vec3.one);
    return base.mul(anim);
}

/// Build one shared mesh containing standing, seated, and first-person body-part
/// variants. Material groups select the pose/style without changing GPU buffers.
pub fn buildMesh(gpa: std.mem.Allocator) !struct { verts: []mesh_gen.Vertex, indices: []u32 } {
    var mb = mesh_gen.MeshBuilder.init(gpa);
    errdefer mb.deinit();

    try appendStanding(&mb, 0, false);
    try appendSitting(&mb, 4, false);
    try appendStanding(&mb, 8, true);
    try appendSitting(&mb, 12, true);

    const verts = try mb.vertices.toOwnedSlice(gpa);
    errdefer gpa.free(verts);
    const indices = try mb.indices.toOwnedSlice(gpa);
    return .{ .verts = verts, .indices = indices };
}

fn appendStanding(mb: *mesh_gen.MeshBuilder, mat_base: u32, first_person: bool) !void {
    // Compact 0.60 m shoulder/glove envelope, matched by the walk capsule and shower entry.
    for ([_]f32{ -0.12, 0.12 }) |x| {
        try addBoxAt(mb, m.Vec3.init(x, 0.10, -0.015), m.Vec3.init(0.20, 0.16, 0.30), mat_base + 2);
        try addBoxAt(mb, m.Vec3.init(x, 0.23, -0.015), m.Vec3.init(0.15, 0.08, 0.18), mat_base + 3);
        try addBoxAt(mb, m.Vec3.init(x, 0.40, 0.0), m.Vec3.init(0.15, 0.34, 0.17), mat_base);
        try addBoxAt(mb, m.Vec3.init(x, 0.66, -0.015), m.Vec3.init(0.19, 0.17, 0.20), mat_base + 2);
        try addBoxAt(mb, m.Vec3.init(x, 0.78, 0.0), m.Vec3.init(0.17, 0.15, 0.19), mat_base);
    }

    // Upper arms, forearms and gloves remain visible when the pilot looks down.
    for ([_]f32{ -0.235, 0.235 }) |x| {
        try addBoxAt(mb, m.Vec3.init(x, 1.03, 0.0), m.Vec3.init(0.09, 0.28, 0.12), mat_base);
        try addBoxAt(mb, m.Vec3.init(x, 0.82, -0.025), m.Vec3.init(0.085, 0.18, 0.11), mat_base + 2);
        try addSphereAt(mb, m.Vec3.init(x, 0.69, -0.045), 0.065, mat_base + 3);
    }
    if (first_person) return;

    // Hip section, pressure torso, chest armor, shoulder plates, and integrated life-support pack.
    try addBoxAt(mb, m.Vec3.init(0.0, 0.83, 0.0), m.Vec3.init(0.38, 0.18, 0.25), mat_base + 2);
    try addBoxAt(mb, m.Vec3.init(0.0, 1.06, 0.0), m.Vec3.init(0.40, 0.46, 0.28), mat_base);
    try addBoxAt(mb, m.Vec3.init(0.0, 1.08, -0.155), m.Vec3.init(0.31, 0.27, 0.045), mat_base + 2);
    try addBoxAt(mb, m.Vec3.init(0.0, 1.07, 0.19), m.Vec3.init(0.31, 0.42, 0.16), mat_base + 2);
    for ([_]f32{ -0.22, 0.22 }) |x| {
        try addBoxAt(mb, m.Vec3.init(x, 1.24, 0.0), m.Vec3.init(0.11, 0.15, 0.19), mat_base + 2);
        try addBoxAt(mb, m.Vec3.init(x, 1.20, -0.10), m.Vec3.init(0.055, 0.055, 0.018), mat_base + 3);
    }

    // Vanguard chevron, rank bars, and chest-mounted nav beacon.
    try addBoxAtRot(mb, m.Vec3.init(-0.042, 1.10, -0.184), m.Vec3.init(0.025, 0.13, 0.018), mat_base + 3, 26.0);
    try addBoxAtRot(mb, m.Vec3.init(0.042, 1.10, -0.184), m.Vec3.init(0.025, 0.13, 0.018), mat_base + 3, -26.0);
    try addBoxAt(mb, m.Vec3.init(0.145, 1.20, -0.186), m.Vec3.init(0.045, 0.025, 0.018), mat_base + 3);
    try addSphereAt(mb, m.Vec3.init(0.0, 0.98, -0.19), 0.026, mat_base + 1);

    // Neck seal, helmet shell, polarized visor, side comms and crown marker.
    try addCylinderAt(mb, m.Vec3.init(0.0, 1.34, 0.0), 0.12, 0.12, 0.10, mat_base + 3);
    try addSphereAt(mb, m.Vec3.init(0.0, 1.53, 0.015), 0.18, mat_base + 2);
    try addBoxAt(mb, m.Vec3.init(0.0, 1.54, -0.14), m.Vec3.init(0.245, 0.14, 0.065), mat_base + 1);
    try addBoxAt(mb, m.Vec3.init(0.0, 1.445, -0.18), m.Vec3.init(0.27, 0.025, 0.025), mat_base + 3);
    try addBoxAt(mb, m.Vec3.init(-0.17, 1.53, 0.015), m.Vec3.init(0.045, 0.095, 0.12), mat_base + 3);
    try addBoxAt(mb, m.Vec3.init(0.17, 1.53, 0.015), m.Vec3.init(0.045, 0.095, 0.12), mat_base + 3);
    try addSphereAt(mb, m.Vec3.init(0.0, 1.73, 0.015), 0.032, mat_base + 3);
}

fn appendSitting(mb: *mesh_gen.MeshBuilder, mat_base: u32, first_person: bool) !void {
    // Seated hips at 0.49 m; bent legs and boots occupy a compact forward envelope.
    for ([_]f32{ -0.12, 0.12 }) |x| {
        try addBoxAt(mb, m.Vec3.init(x, 0.40, -0.21), m.Vec3.init(0.17, 0.17, 0.43), mat_base);
        try addBoxAt(mb, m.Vec3.init(x, 0.22, -0.43), m.Vec3.init(0.15, 0.34, 0.16), mat_base);
        try addBoxAt(mb, m.Vec3.init(x, 0.095, -0.52), m.Vec3.init(0.19, 0.15, 0.25), mat_base + 2);
    }
    // Elbows bend naturally to gloves resting on the thighs.
    for ([_]f32{ -0.225, 0.225 }) |x| {
        try addBoxAt(mb, m.Vec3.init(x, 0.91, -0.02), m.Vec3.init(0.09, 0.26, 0.12), mat_base);
        try addBoxAt(mb, m.Vec3.init(x * 0.78, 0.70, -0.20), m.Vec3.init(0.08, 0.16, 0.12), mat_base + 2);
        try addSphereAt(mb, m.Vec3.init(x * 0.72, 0.60, -0.29), 0.06, mat_base + 3);
    }
    if (first_person) return;

    try addBoxAt(mb, m.Vec3.init(0.0, 0.49, 0.0), m.Vec3.init(0.38, 0.24, 0.28), mat_base + 2);
    try addBoxAt(mb, m.Vec3.init(0.0, 0.91, 0.0), m.Vec3.init(0.40, 0.48, 0.28), mat_base);
    try addBoxAt(mb, m.Vec3.init(0.0, 0.94, -0.155), m.Vec3.init(0.31, 0.27, 0.045), mat_base + 2);
    try addBoxAt(mb, m.Vec3.init(0.0, 0.92, 0.19), m.Vec3.init(0.31, 0.40, 0.16), mat_base + 2);
    for ([_]f32{ -0.22, 0.22 }) |x| {
        try addBoxAt(mb, m.Vec3.init(x, 1.12, 0.0), m.Vec3.init(0.11, 0.15, 0.19), mat_base + 2);
    }
    try addBoxAtRot(mb, m.Vec3.init(-0.042, 0.96, -0.184), m.Vec3.init(0.025, 0.13, 0.018), mat_base + 3, 26.0);
    try addBoxAtRot(mb, m.Vec3.init(0.042, 0.96, -0.184), m.Vec3.init(0.025, 0.13, 0.018), mat_base + 3, -26.0);
    try addCylinderAt(mb, m.Vec3.init(0.0, 1.20, 0.0), 0.12, 0.12, 0.10, mat_base + 3);
    try addSphereAt(mb, m.Vec3.init(0.0, 1.39, 0.015), 0.17, mat_base + 2);
    try addBoxAt(mb, m.Vec3.init(0.0, 1.40, -0.135), m.Vec3.init(0.23, 0.12, 0.06), mat_base + 1);
    try addBoxAt(mb, m.Vec3.init(0.0, 1.315, -0.17), m.Vec3.init(0.25, 0.024, 0.022), mat_base + 3);
    try addBoxAt(mb, m.Vec3.init(-0.16, 1.39, 0.015), m.Vec3.init(0.04, 0.09, 0.11), mat_base + 3);
    try addBoxAt(mb, m.Vec3.init(0.16, 1.39, 0.015), m.Vec3.init(0.04, 0.09, 0.11), mat_base + 3);
}

fn addBoxAt(mb: *mesh_gen.MeshBuilder, center: m.Vec3, size: m.Vec3, mat: u32) !void {
    try addBoxAtHalf(mb, center, size.scale(0.5), mat);
}

fn addBoxAtHalf(mb: *mesh_gen.MeshBuilder, center: m.Vec3, half_size: m.Vec3, mat: u32) !void {
    const start = mb.vertices.items.len;
    try mb.appendBevelBox(half_size, 0.012, 0.88, 0, mat);
    for (mb.vertices.items[start..]) |*v| {
        v.pos[0] += center.x;
        v.pos[1] += center.y;
        v.pos[2] += center.z;
    }
}

fn addBoxAtRot(mb: *mesh_gen.MeshBuilder, center: m.Vec3, size: m.Vec3, mat: u32, rot_deg: f32) !void {
    const start = mb.vertices.items.len;
    try mb.appendBevelBox(size.scale(0.5), 0.004, 0.88, 0, mat);
    const a = std.math.degreesToRadians(rot_deg);
    const c = @cos(a);
    const s = @sin(a);
    for (mb.vertices.items[start..]) |*v| {
        const x = v.pos[0];
        const y = v.pos[1];
        v.pos[0] = center.x + x * c - y * s;
        v.pos[1] = center.y + x * s + y * c;
        v.pos[2] += center.z;
        const nx = v.normal[0];
        const ny = v.normal[1];
        v.normal[0] = nx * c - ny * s;
        v.normal[1] = nx * s + ny * c;
    }
}

fn addCylinderAt(mb: *mesh_gen.MeshBuilder, center: m.Vec3, r_bottom: f32, r_top: f32, h: f32, mat: u32) !void {
    const start = mb.vertices.items.len;
    try mb.appendCylinder(r_bottom, r_top, h, 12, 0.006, 0.88, 0, mat);
    for (mb.vertices.items[start..]) |*v| {
        v.pos[0] += center.x;
        v.pos[1] += center.y;
        v.pos[2] += center.z;
    }
}

fn addSphereAt(mb: *mesh_gen.MeshBuilder, center: m.Vec3, r: f32, mat: u32) !void {
    const start = mb.vertices.items.len;
    try mb.appendSphere(m.Vec3.init(r, r, r), 7, 12, 0, mat);
    for (mb.vertices.items[start..]) |*v| {
        v.pos[0] += center.x;
        v.pos[1] += center.y;
        v.pos[2] += center.z;
    }
}

/// Procedural frame at the eye. Local -Z is the nose. Does not follow head look.
pub fn cockpitMatrix(anchor: m.Vec3, right: m.Vec3, up: m.Vec3, fwd: m.Vec3) m.Mat4 {
    return .{
        .cols = .{
            m.Vec4.fromVec3(right, 0),
            m.Vec4.fromVec3(up, 0),
            m.Vec4.fromVec3(fwd.scale(-1), 0),
            m.Vec4.fromVec3(anchor, 1),
        },
    };
}

/// Places a piloted craft scene so its local `seat_eye_local` sits on `eye`.
/// Local -Z stays the nose, so the bridge/dash banks and pitches with the hull.
pub fn craftMount(eye: m.Vec3, seat_eye_local: m.Vec3, right: m.Vec3, up: m.Vec3, fwd: m.Vec3) m.Mat4 {
    const rotated = right.scale(seat_eye_local.x).add(up.scale(seat_eye_local.y)).sub(fwd.scale(seat_eye_local.z));
    return cockpitMatrix(eye.sub(rotated), right, up, fwd);
}

/// Places the skiff cabin so its seat eye (0, 1.28, -0.35) sits on `eye`.
/// Local -Z stays the nose, so the dash banks and pitches with the hull.
pub fn cockpitMount(eye: m.Vec3, right: m.Vec3, up: m.Vec3, fwd: m.Vec3) m.Mat4 {
    return craftMount(eye, m.Vec3.init(0.0, 1.28, -0.35), right, up, fwd);
}

pub fn buildCockpit(gpa: std.mem.Allocator) !struct { verts: []mesh_gen.Vertex, indices: []u32 } {
    var mb = mesh_gen.MeshBuilder.init(gpa);
    errdefer mb.deinit();
    const frame: u32 = 0;
    const dash: u32 = 1;
    const lamp: u32 = 2;
    // Side rails and a brow — clear down the center so the city stays visible.
    try addBoxAtHalf(&mb, m.Vec3.init(-0.36, -0.02, -0.62), m.Vec3.init(0.045, 0.52, 0.16), frame);
    try addBoxAtHalf(&mb, m.Vec3.init(0.36, -0.02, -0.62), m.Vec3.init(0.045, 0.52, 0.16), frame);
    try addBoxAtHalf(&mb, m.Vec3.init(0.0, 0.30, -0.70), m.Vec3.init(0.78, 0.04, 0.08), frame);
    try addBoxAtHalf(&mb, m.Vec3.init(0.0, -0.32, -0.58), m.Vec3.init(0.72, 0.10, 0.22), dash);
    try addBoxAtHalf(&mb, m.Vec3.init(0.0, 0.02, 0.42), m.Vec3.init(0.70, 0.48, 0.05), frame);
    try addBoxAtHalf(&mb, m.Vec3.init(-0.22, -0.26, -0.70), m.Vec3.init(0.04, 0.03, 0.04), lamp);
    try addBoxAtHalf(&mb, m.Vec3.init(0.22, -0.26, -0.70), m.Vec3.init(0.04, 0.03, 0.04), lamp);
    const verts = try mb.vertices.toOwnedSlice(gpa);
    errdefer gpa.free(verts);
    const indices = try mb.indices.toOwnedSlice(gpa);
    return .{ .verts = verts, .indices = indices };
}

pub fn cockpitMaterials() [3]eval.MatGpu {
    return .{
        .{
            .albedo_rough = m.Vec4.init(0.45, 0.50, 0.56, 0.32),
            .emissive_metal = m.Vec4.init(0.02, 0.03, 0.04, 0.72),
            .pattern = m.Vec4.init(2, 2.0, 0.12, 0),
        },
        .{
            .albedo_rough = m.Vec4.init(0.08, 0.09, 0.11, 0.45),
            .emissive_metal = m.Vec4.init(0.01, 0.02, 0.03, 0.2),
            .pattern = m.Vec4.init(0, 1, 0, 0),
        },
        .{
            .albedo_rough = m.Vec4.init(0.3, 0.85, 1.0, 0.2),
            .emissive_metal = m.Vec4.init(0.15, 0.7, 1.1, 0.0),
            .pattern = m.Vec4.init(0, 1, 0, 0),
        },
    };
}

pub fn suitMaterials(body_pose: BodyPose, style: DrawStyle) [AVATAR_MAT_COUNT]eval.MatGpu {
    var out: [AVATAR_MAT_COUNT]eval.MatGpu = undefined;
    const hidden = eval.MatGpu{
        .albedo_rough = m.Vec4.init(0, 0, 0, 1),
        .pattern = m.Vec4.init(19, 1, 0, 0),
    };
    @memset(&out, hidden);

    const group: usize = switch (style) {
        .full => if (body_pose == .sitting) 1 else 0,
        .first_person => if (body_pose == .sitting) 3 else 2,
    };
    const base = group * 4;
    out[base + 0] = .{
        .albedo_rough = m.Vec4.init(0.065, 0.105, 0.17, 0.52),
        .emissive_metal = m.Vec4.init(0.018, 0.030, 0.052, 0.12),
        .pattern = m.Vec4.init(4, 3.2, 0.18, 0.12),
    };
    out[base + 1] = .{
        .albedo_rough = m.Vec4.init(0.035, 0.13, 0.20, 0.10),
        .emissive_metal = m.Vec4.init(0.025, 0.11, 0.16, 0.78),
        .optic = m.Vec4.init(0, 1.45, 0.36, 0.045),
    };
    out[base + 2] = .{
        .albedo_rough = m.Vec4.init(0.66, 0.76, 0.83, 0.34),
        .emissive_metal = m.Vec4.init(0.015, 0.022, 0.030, 0.36),
        .pattern = m.Vec4.init(2, 2.4, 0.12, 0),
    };
    out[base + 3] = .{
        .albedo_rough = m.Vec4.init(0.96, 0.30, 0.065, 0.30),
        .emissive_metal = m.Vec4.init(0.14, 0.035, 0.008, 0.22),
        .pattern = m.Vec4.init(0, 1, 0, 0),
    };
    return out;
}

test "Vanguard suit proportions match the walker and cabin shower clearances" {
    const mesh = try buildMesh(std.testing.allocator);
    defer std.testing.allocator.free(mesh.verts);
    defer std.testing.allocator.free(mesh.indices);

    var min_x = std.math.inf(f32);
    var max_x = -std.math.inf(f32);
    var min_y = std.math.inf(f32);
    var max_y = -std.math.inf(f32);
    var seated_max_y: f32 = 0.0;
    for (mesh.verts) |v| {
        const group = @as(usize, @intFromFloat(v.ids[1])) / 4;
        if (group == 0) {
            min_x = @min(min_x, v.pos[0]);
            max_x = @max(max_x, v.pos[0]);
            min_y = @min(min_y, v.pos[1]);
            max_y = @max(max_y, v.pos[1]);
        } else if (group == 1) {
            seated_max_y = @max(seated_max_y, v.pos[1]);
        }
    }

    const width = max_x - min_x;
    try std.testing.expectApproxEqAbs(cam_mod.PLAYER_STANDING_HEIGHT, max_y - min_y, 0.03);
    try std.testing.expect(width <= 2.0 * cam_mod.WALKER_BODY_RADIUS + 0.001);
    try std.testing.expect(seated_max_y < max_y);
    try std.testing.expect(2.0 * cam_mod.WALKER_BODY_RADIUS < 0.69); // shower entry gap
    try std.testing.expect(2.0 * cam_mod.WALKER_BODY_RADIUS < 0.88); // shower tray width
}

//! Player view settings, third-person chase, and low-poly crew avatar mesh.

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
    return m.Vec3.init(pose.pos.x, pose.pos.y - 1.52, pose.pos.z);
}

/// World matrix placing the avatar at the player's feet, yaw-aligned with look (flattened).
pub fn worldMatrix(pose: cam_mod.Pose) m.Mat4 {
    const feet = feetPos(pose);
    // Face the look direction on XZ (yaw 0 looks -Z).
    const yaw_deg = std.math.radiansToDegrees(pose.yaw);
    return m.Mat4.fromTRS(feet, m.Vec3.init(0, yaw_deg, 0), m.Vec3.one);
}

/// Build a standing crew suit (local origin at feet, facing -Z). Uses node_id 0 and mat 0/1.
pub fn buildMesh(gpa: std.mem.Allocator) !struct { verts: []mesh_gen.Vertex, indices: []u32 } {
    var mb = mesh_gen.MeshBuilder.init(gpa);
    errdefer mb.deinit();

    const suit: u32 = 0;
    const visor: u32 = 1;
    const accent: u32 = 2;

    try addBoxAt(&mb, m.Vec3.init(-0.11, 0.07, 0.02), m.Vec3.init(0.13, 0.14, 0.24), suit);
    try addBoxAt(&mb, m.Vec3.init(0.11, 0.07, 0.02), m.Vec3.init(0.13, 0.14, 0.24), suit);
    // Legs
    try addBoxAt(&mb, m.Vec3.init(-0.11, 0.42, 0.0), m.Vec3.init(0.15, 0.58, 0.17), suit);
    try addBoxAt(&mb, m.Vec3.init(0.11, 0.42, 0.0), m.Vec3.init(0.15, 0.58, 0.17), suit);
    // Torso + pack
    try addBoxAt(&mb, m.Vec3.init(0.0, 0.98, 0.0), m.Vec3.init(0.40, 0.56, 0.26), suit);
    try addBoxAt(&mb, m.Vec3.init(0.0, 1.00, 0.18), m.Vec3.init(0.32, 0.42, 0.14), accent);
    // Arms
    try addBoxAt(&mb, m.Vec3.init(-0.30, 0.96, 0.0), m.Vec3.init(0.11, 0.46, 0.11), suit);
    try addBoxAt(&mb, m.Vec3.init(0.30, 0.96, 0.0), m.Vec3.init(0.11, 0.46, 0.11), suit);
    // Helmet
    try addSphereAt(&mb, m.Vec3.init(0.0, 1.42, 0.02), 0.17, suit);
    // Visor
    try addBoxAt(&mb, m.Vec3.init(0.0, 1.42, -0.13), m.Vec3.init(0.20, 0.11, 0.05), visor);
    // Shoulder lamps
    try addBoxAt(&mb, m.Vec3.init(-0.22, 1.22, -0.08), m.Vec3.init(0.06, 0.05, 0.06), accent);
    try addBoxAt(&mb, m.Vec3.init(0.22, 1.22, -0.08), m.Vec3.init(0.06, 0.05, 0.06), accent);

    const verts = try mb.vertices.toOwnedSlice(gpa);
    errdefer gpa.free(verts);
    const indices = try mb.indices.toOwnedSlice(gpa);
    return .{ .verts = verts, .indices = indices };
}

fn addBoxAt(mb: *mesh_gen.MeshBuilder, center: m.Vec3, size: m.Vec3, mat: u32) !void {
    const start = mb.vertices.items.len;
    try mb.appendBox(size, 0.88, 0, mat);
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

/// Places the skiff cabin so its seat eye (0, 1.28, -0.35) sits on `eye`.
/// Local -Z stays the nose, so the dash banks and pitches with the hull.
pub fn cockpitMount(eye: m.Vec3, right: m.Vec3, up: m.Vec3, fwd: m.Vec3) m.Mat4 {
    const rotated = up.scale(1.28).add(fwd.scale(0.35));
    return cockpitMatrix(eye.sub(rotated), right, up, fwd);
}

pub fn buildCockpit(gpa: std.mem.Allocator) !struct { verts: []mesh_gen.Vertex, indices: []u32 } {
    var mb = mesh_gen.MeshBuilder.init(gpa);
    errdefer mb.deinit();
    const frame: u32 = 0;
    const dash: u32 = 1;
    const lamp: u32 = 2;
    // Side rails and a brow — clear down the center so the city stays visible.
    try addBoxAt(&mb, m.Vec3.init(-0.36, -0.02, -0.62), m.Vec3.init(0.045, 0.52, 0.16), frame);
    try addBoxAt(&mb, m.Vec3.init(0.36, -0.02, -0.62), m.Vec3.init(0.045, 0.52, 0.16), frame);
    try addBoxAt(&mb, m.Vec3.init(0.0, 0.30, -0.70), m.Vec3.init(0.78, 0.04, 0.08), frame);
    try addBoxAt(&mb, m.Vec3.init(0.0, -0.32, -0.58), m.Vec3.init(0.72, 0.10, 0.22), dash);
    try addBoxAt(&mb, m.Vec3.init(0.0, 0.02, 0.42), m.Vec3.init(0.70, 0.48, 0.05), frame);
    try addBoxAt(&mb, m.Vec3.init(-0.22, -0.26, -0.70), m.Vec3.init(0.04, 0.03, 0.04), lamp);
    try addBoxAt(&mb, m.Vec3.init(0.22, -0.26, -0.70), m.Vec3.init(0.04, 0.03, 0.04), lamp);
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

pub fn suitMaterials() [3]eval.MatGpu {
    return .{
        // suit
        .{
            .albedo_rough = m.Vec4.init(0.42, 0.48, 0.55, 0.38),
            .emissive_metal = m.Vec4.init(0.04, 0.05, 0.06, 0.35),
            .pattern = m.Vec4.init(3, 1.2, 0.15, 0),
        },
        // visor
        .{
            .albedo_rough = m.Vec4.init(0.12, 0.55, 0.75, 0.12),
            .emissive_metal = m.Vec4.init(0.08, 0.22, 0.35, 0.2),
            .pattern = m.Vec4.init(0, 1, 0, 0),
        },
        // accent / pack
        .{
            .albedo_rough = m.Vec4.init(0.85, 0.45, 0.15, 0.35),
            .emissive_metal = m.Vec4.init(0.35, 0.18, 0.05, 0.15),
            .pattern = m.Vec4.init(0, 1, 0, 0),
        },
    };
}

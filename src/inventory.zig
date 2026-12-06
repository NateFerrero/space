//! Per-saved-game inventory and custom dynamic 3D objects.
//!
//! Each save file (`~/.space/save.zon`, or `SPACE_SAVE_FILE` / `SPACE_SAVE`) owns a sibling
//! inventory manifest in the same folder (`<stem>_inventory.zon`, e.g. `~/.space/save_inventory.zon`).
//! Custom 3D item models live in that save folder (e.g. `~/.space/items/rare_flashlight.dfs`) —
//! completely outside the main Space install — and are parsed with the standard `.dfs` parser,
//! compiled into a batched dynamic mesh, and evaluated every frame with live per-item runtime vars:
//!   `item_on`, `item_battery`, `item_power`, `item_equipped`, `item_carried`.

const std = @import("std");
const math = std.math;
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Ast = std.zig.Ast;
const Zoir = std.zig.Zoir;
const ZonGen = std.zig.ZonGen;

const m = @import("math.zig");
const cam_mod = @import("camera.zig");
const CameraBasis = cam_mod.CameraBasis;
const FontAtlas = @import("ui/font.zig").FontAtlas;
const model = @import("scene/model.zig");
const dfs_parser = @import("scene/dfs_parser.zig");
const eval = @import("scene/evaluator.zig");
const mesh_gen = @import("scene/mesh_gen.zig");
const state_mod = @import("scene/state.zig");
const addon_mod = @import("scene/addon.zig");

pub const MAX_PICKUP_DISTANCE: f32 = 4.2;
pub const MAX_PLACE_DISTANCE: f32 = 3.2;
pub const MAX_PLACE_RAY_DISTANCE: f32 = 14.0;
pub const PLACE_ANIM_DURATION: f32 = 0.38;
const AUTOSAVE_INTERVAL_SEC: f32 = 5.0;

pub const PlacementTarget = struct {
    has_hit: bool = false,
    in_range: bool = false,
    hit_pos: m.Vec3 = m.Vec3.zero,
    hit_normal: m.Vec3 = m.Vec3.up,
    distance: f32 = 0.0,
    world_pos: m.Vec3 = m.Vec3.zero,
    world_rot: m.Vec3 = m.Vec3.zero,
};

pub const PlacementAnim = struct {
    active: bool = false,
    item_idx: usize = 0,
    elapsed: f32 = 0.0,
    duration: f32 = PLACE_ANIM_DURATION,
    start_pos: m.Vec3 = m.Vec3.zero,
    start_rot: m.Mat4 = m.Mat4.identity,
    end_pos: m.Vec3 = m.Vec3.zero,
    end_rot_deg: m.Vec3 = m.Vec3.zero,
    end_rot: m.Mat4 = m.Mat4.identity,
    scale: f32 = 1.0,
    move_char: bool = false,
    char_start_x: f32 = 0.0,
    char_start_z: f32 = 0.0,
    char_end_x: f32 = 0.0,
    char_end_z: f32 = 0.0,
};

/// Compute the world origin for an item rotated by `rot_deg` so its 3D hitbox rests
/// flush on top of `hit_pos` along `hit_normal` without sinking into the surface.
pub fn computeFlushPlacementOrigin(
    hit_pos: m.Vec3,
    hit_normal: m.Vec3,
    rot_deg: m.Vec3,
    scale: f32,
    hitbox_offset: m.Vec3,
    hitbox_half: m.Vec3,
) m.Vec3 {
    const n = if (hit_normal.lenSq() > 1e-6) hit_normal.normalize() else m.Vec3.up;
    const rot_scl = m.Mat4.fromTRS(m.Vec3.zero, rot_deg, m.Vec3.init(scale, scale, scale));
    var min_proj: f32 = 1e9;
    inline for (.{ -1.0, 1.0 }) |sx| {
        inline for (.{ -1.0, 1.0 }) |sy| {
            inline for (.{ -1.0, 1.0 }) |sz| {
                const c_local = m.Vec3.init(
                    hitbox_offset.x + sx * hitbox_half.x,
                    hitbox_offset.y + sy * hitbox_half.y,
                    hitbox_offset.z + sz * hitbox_half.z,
                );
                const c_rot = rot_scl.transformPoint(c_local);
                const proj = c_rot.dot(n);
                if (proj < min_proj) min_proj = proj;
            }
        }
    }
    return hit_pos.add(n.scale(-min_proj + 0.001));
}

/// Extract Euler angles (degrees) matching `Mat4.fromTRS` (`Rz * Ry * Rx`) from a rigid rotation matrix.
pub fn extractEulerDeg(mat: m.Mat4) m.Vec3 {
    const c0 = mat.cols[0].xyz().normalize();
    const c1 = mat.cols[1].xyz().normalize();
    const c2 = mat.cols[2].xyz().normalize();
    const sy = m.clamp(-c0.z, -1.0, 1.0);
    const ry = math.asin(sy);
    var rx: f32 = 0.0;
    var rz: f32 = 0.0;
    if (@abs(sy) < 0.9998) {
        rx = math.atan2(c1.z, c2.z);
        rz = math.atan2(c0.y, c0.x);
    } else {
        rx = 0.0;
        rz = math.atan2(-c1.x, c1.y);
    }
    return m.Vec3.init(
        math.radiansToDegrees(rx),
        math.radiansToDegrees(ry),
        math.radiansToDegrees(rz),
    );
}

const Quat = struct {
    x: f32,
    y: f32,
    z: f32,
    w: f32,

    fn fromRotMat(mat: m.Mat4) Quat {
        const c0 = mat.cols[0].xyz().normalize();
        const c1 = mat.cols[1].xyz().normalize();
        const c2 = mat.cols[2].xyz().normalize();
        const trace = c0.x + c1.y + c2.z;
        var q: Quat = undefined;
        if (trace > 0.0) {
            const s = @sqrt(trace + 1.0) * 2.0;
            q = .{ .w = 0.25 * s, .x = (c1.z - c2.y) / s, .y = (c2.x - c0.z) / s, .z = (c0.y - c1.x) / s };
        } else if (c0.x > c1.y and c0.x > c2.z) {
            const s = @sqrt(1.0 + c0.x - c1.y - c2.z) * 2.0;
            q = .{ .w = (c1.z - c2.y) / s, .x = 0.25 * s, .y = (c1.x + c0.y) / s, .z = (c2.x + c0.z) / s };
        } else if (c1.y > c2.z) {
            const s = @sqrt(1.0 + c1.y - c0.x - c2.z) * 2.0;
            q = .{ .w = (c2.x - c0.z) / s, .x = (c1.x + c0.y) / s, .y = 0.25 * s, .z = (c2.y + c1.z) / s };
        } else {
            const s = @sqrt(1.0 + c2.z - c0.x - c1.y) * 2.0;
            q = .{ .w = (c0.y - c1.x) / s, .x = (c2.x + c0.z) / s, .y = (c2.y + c1.z) / s, .z = 0.25 * s };
        }
        const inv = 1.0 / @max(@sqrt(q.x * q.x + q.y * q.y + q.z * q.z + q.w * q.w), 1e-6);
        return .{ .x = q.x * inv, .y = q.y * inv, .z = q.z * inv, .w = q.w * inv };
    }

    fn slerp(a: Quat, b_in: Quat, t: f32) Quat {
        var b = b_in;
        var d = a.x * b.x + a.y * b.y + a.z * b.z + a.w * b.w;
        if (d < 0.0) {
            d = -d;
            b = .{ .x = -b.x, .y = -b.y, .z = -b.z, .w = -b.w };
        }
        if (d > 0.9995) {
            const rx = m.lerp(a.x, b.x, t);
            const ry = m.lerp(a.y, b.y, t);
            const rz = m.lerp(a.z, b.z, t);
            const rw = m.lerp(a.w, b.w, t);
            const inv = 1.0 / @max(@sqrt(rx * rx + ry * ry + rz * rz + rw * rw), 1e-6);
            return .{ .x = rx * inv, .y = ry * inv, .z = rz * inv, .w = rw * inv };
        }
        const theta0 = math.acos(m.clamp(d, -1.0, 1.0));
        const sin0 = @sin(theta0);
        const s0 = @sin((1.0 - t) * theta0) / sin0;
        const s1 = @sin(t * theta0) / sin0;
        return .{
            .x = a.x * s0 + b.x * s1,
            .y = a.y * s0 + b.y * s1,
            .z = a.z * s0 + b.z * s1,
            .w = a.w * s0 + b.w * s1,
        };
    }

    fn toMat4(q: Quat, pos: m.Vec3, scl: f32) m.Mat4 {
        const xx = q.x * q.x;
        const yy = q.y * q.y;
        const zz = q.z * q.z;
        const xy = q.x * q.y;
        const xz = q.x * q.z;
        const yz = q.y * q.z;
        const wx = q.w * q.x;
        const wy = q.w * q.y;
        const wz = q.w * q.z;
        return .{
            .cols = .{
                m.Vec4.init((1.0 - 2.0 * (yy + zz)) * scl, (2.0 * (xy + wz)) * scl, (2.0 * (xz - wy)) * scl, 0.0),
                m.Vec4.init((2.0 * (xy - wz)) * scl, (1.0 - 2.0 * (xx + zz)) * scl, (2.0 * (yz + wx)) * scl, 0.0),
                m.Vec4.init((2.0 * (xz + wy)) * scl, (2.0 * (yz - wx)) * scl, (1.0 - 2.0 * (xx + yy)) * scl, 0.0),
                m.Vec4.fromVec3(pos, 1.0),
            },
        };
    }
};

pub fn evalPlacementAnimMatrix(anim: *const PlacementAnim) m.Mat4 {
    const raw = m.clamp(anim.elapsed / @max(anim.duration, 0.05), 0.0, 1.0);
    // Smooth cubic ease-out for crisp placement feel
    const inv = 1.0 - raw;
    const ease = 1.0 - inv * inv * inv;
    const arc_y = 0.055 * @sin(math.pi * ease);
    const pos = anim.start_pos.lerp(anim.end_pos, ease).add(m.Vec3.init(0.0, arc_y, 0.0));
    const q = Quat.slerp(Quat.fromRotMat(anim.start_rot), Quat.fromRotMat(anim.end_rot), ease);
    return q.toMat4(pos, anim.scale);
}

pub const Rarity = enum(u8) {
    common = 0,
    uncommon = 1,
    rare = 2,
    epic = 3,
    custom = 4,

    pub fn name(self: Rarity) []const u8 {
        return switch (self) {
            .common => "common",
            .uncommon => "uncommon",
            .rare => "rare",
            .epic => "epic",
            .custom => "custom",
        };
    }

    pub fn badge(self: Rarity) []const u8 {
        return switch (self) {
            .common => "COMMON",
            .uncommon => "UNCOMMON",
            .rare => "RARE",
            .epic => "EPIC",
            .custom => "CUSTOM",
        };
    }

    pub fn color(self: Rarity) m.Vec4 {
        return switch (self) {
            .common => m.Vec4.init(0.76, 0.80, 0.86, 1.0),
            .uncommon => m.Vec4.init(0.32, 0.88, 0.56, 1.0),
            .rare => m.Vec4.init(0.30, 0.86, 1.00, 1.0),
            .epic => m.Vec4.init(0.96, 0.68, 0.24, 1.0),
            .custom => m.Vec4.init(0.86, 0.54, 0.98, 1.0),
        };
    }

    pub fn parse(raw: []const u8) Rarity {
        if (std.mem.eql(u8, raw, "uncommon")) return .uncommon;
        if (std.mem.eql(u8, raw, "rare")) return .rare;
        if (std.mem.eql(u8, raw, "epic")) return .epic;
        if (std.mem.eql(u8, raw, "custom")) return .custom;
        return .common;
    }
};

pub const Location = enum(u8) {
    world = 0,
    inventory = 1,

    pub fn name(self: Location) []const u8 {
        return switch (self) {
            .world => "world",
            .inventory => "inventory",
        };
    }

    pub fn parse(raw: []const u8) Location {
        if (std.mem.eql(u8, raw, "inventory")) return .inventory;
        return .world;
    }
};

pub const Item = struct {
    id: []u8,
    name: []u8,
    description: []u8,
    rarity: Rarity = .common,
    /// Path to custom `.dfs` model file, resolved relative to the save folder when not absolute.
    model: []u8,
    location: Location = .world,
    /// Basename of the host or stitched add-on room (e.g. `"deck_a.dfs"`) when `location == .world`.
    scene: []u8,
    pos: m.Vec3 = m.Vec3.zero,
    rot: m.Vec3 = m.Vec3.zero,
    scale: f32 = 1.0,

    /// Local-space hitbox half-extents (metres). If zero on load, auto-derived from the compiled mesh AABB.
    hitbox: m.Vec3 = m.Vec3.zero,
    /// Offset from item local origin to hitbox center (metres).
    hitbox_offset: m.Vec3 = m.Vec3.zero,
    /// When true, blocks player walking horizontally in addition to ray picking.
    solid: bool = false,
    carryable: bool = true,
    equippable: bool = true,
    /// First-person right-hand camera-space offset (+X right, +Y up, -Z forward).
    hold_pos: m.Vec3 = m.Vec3.init(0.24, -0.22, -0.42),
    hold_rot: m.Vec3 = m.Vec3.init(-4.0, 4.0, 0.0),
    mass_kg: f32 = 0.5,

    has_power: bool = false,
    powered_on: bool = false,
    battery: f32 = 1.0,
    /// Fraction of battery drained per second while `powered_on` (0 = infinite).
    battery_drain: f32 = 0.0,
    rechargeable: bool = false,

    has_light: bool = false,
    light_offset: m.Vec3 = m.Vec3.init(0.0, 0.04, -0.14),
    light_dir: m.Vec3 = m.Vec3.init(0.0, 0.0, -1.0),
    light_color: m.Vec3 = m.Vec3.init(1.0, 0.94, 0.80),
    light_intensity: f32 = 4.0,
    light_range: f32 = 15.0,
    light_inner_deg: f32 = 12.0,
    light_outer_deg: f32 = 28.0,

    // Runtime-only loaded mesh & frame state (never persisted)
    loaded_scene: ?model.Scene = null,
    loaded_comp: ?eval.CompiledWorkspace = null,
    load_error: ?[]u8 = null,
    node_offset: u32 = 0,
    node_count: u32 = 0,
    mat_offset: u32 = 0,
    mat_count: u32 = 0,
    last_world: m.Mat4 = m.Mat4.identity,
    visible_world: bool = false,

    pub fn deinit(self: *Item, gpa: Allocator) void {
        if (self.loaded_comp) |*c| c.deinit();
        if (self.loaded_scene) |*s| s.deinit();
        if (self.load_error) |e| gpa.free(e);
        gpa.free(self.id);
        gpa.free(self.name);
        gpa.free(self.description);
        gpa.free(self.model);
        gpa.free(self.scene);
        self.* = undefined;
    }

    pub fn effectiveHitbox(self: *const Item) m.Vec3 {
        return m.Vec3.init(
            @max(self.hitbox.x, 0.04),
            @max(self.hitbox.y, 0.04),
            @max(self.hitbox.z, 0.04),
        );
    }

    pub fn worldCenter(self: *const Item) m.Vec3 {
        return self.last_world.transformPoint(self.hitbox_offset.scale(self.scale));
    }

    pub fn effectivePower(self: *const Item, scene_time: f32) f32 {
        if (!self.has_power or !self.powered_on) return 0.0;
        if (self.battery <= 0.0001) return 0.0;
        if (self.battery >= 0.14) return 1.0;
        const low_norm = m.clamp(self.battery / 0.14, 0.0, 1.0);
        const sputter = 0.72 + 0.28 * @sin(scene_time * 31.0 + @sin(scene_time * 13.7) * 2.5);
        return m.lerp(0.32, 1.0, low_norm) * m.lerp(sputter, 1.0, low_norm);
    }
};

pub const ToggleResult = enum {
    no_equipped,
    not_powerable,
    battery_depleted,
    turned_on,
    turned_off,
};

pub const HoveredItem = struct {
    item_idx: usize,
    distance: f32,
    anchor_x: f32,
    anchor_y: f32,
    hit_by_ray: bool,
};

pub const StepResult = struct {
    depleted_item_idx: ?usize = null,
    should_autosave: bool = false,
};

pub const ParseError = error{
    InvalidInventorySyntax,
    InvalidInventoryFormat,
    OutOfMemory,
};

/// Derive the sibling per-save inventory manifest path in the same folder as `save_path`:
/// `~/.space/save.zon` -> `~/.space/save_inventory.zon`
/// `~/.space/slot2.zon` -> `~/.space/slot2_inventory.zon`
pub fn resolveInventoryPath(gpa: Allocator, save_path: []const u8) Allocator.Error![]u8 {
    const dir = std.fs.path.dirname(save_path);
    const base = std.fs.path.basename(save_path);
    const stem = if (std.mem.endsWith(u8, base, ".zon") and base.len > 4)
        base[0 .. base.len - 4]
    else if (base.len > 0)
        base
    else
        "save";
    const inv_name = try std.fmt.allocPrint(gpa, "{s}_inventory.zon", .{stem});
    defer gpa.free(inv_name);
    if (dir) |d| {
        return std.fs.path.join(gpa, &.{ d, inv_name });
    }
    return gpa.dupe(u8, inv_name);
}

/// Resolve a custom item `.dfs` model path relative to the save folder (`dirname(save_path)`).
pub fn resolveModelPath(gpa: Allocator, save_path: []const u8, model_path: []const u8) Allocator.Error![]u8 {
    if (std.fs.path.isAbsolute(model_path)) {
        return gpa.dupe(u8, model_path);
    }
    if (std.fs.path.dirname(save_path)) |d| {
        return std.fs.path.join(gpa, &.{ d, model_path });
    }
    return gpa.dupe(u8, model_path);
}

fn writeZonString(w: anytype, s: []const u8) !void {
    try w.writeByte('"');
    for (s) |ch| {
        switch (ch) {
            '\\' => try w.writeAll("\\\\"),
            '"' => try w.writeAll("\\\""),
            '\n' => try w.writeAll("\\n"),
            '\r' => try w.writeAll("\\r"),
            '\t' => try w.writeAll("\\t"),
            else => {
                if (ch < 0x20) {
                    try w.print("\\x{x:0>2}", .{ch});
                } else {
                    try w.writeByte(ch);
                }
            },
        }
    }
    try w.writeByte('"');
}

fn zoirAsFloat(zoir: *const Zoir, idx: Zoir.Node.Index) ParseError!f32 {
    return switch (idx.get(zoir)) {
        .int_literal => |il| switch (il) {
            .small => |v| @floatFromInt(v),
            .big => |b| @floatCast(b.toFloat(f64, .nearest_even)[0]),
        },
        .float_literal => |f| @floatCast(f),
        else => error.InvalidInventoryFormat,
    };
}

fn zoirAsBool(zoir: *const Zoir, idx: Zoir.Node.Index) ParseError!bool {
    return switch (idx.get(zoir)) {
        .true => true,
        .false => false,
        else => error.InvalidInventoryFormat,
    };
}

fn zoirAsString(zoir: *const Zoir, idx: Zoir.Node.Index) ParseError![]const u8 {
    return switch (idx.get(zoir)) {
        .string_literal => |s| s,
        else => error.InvalidInventoryFormat,
    };
}

fn zoirAsEnumName(zoir: *const Zoir, idx: Zoir.Node.Index) ParseError![]const u8 {
    return switch (idx.get(zoir)) {
        .enum_literal => |nts| nts.get(zoir),
        .string_literal => |s| s,
        else => error.InvalidInventoryFormat,
    };
}

fn zoirAsVec3(zoir: *const Zoir, idx: Zoir.Node.Index) ParseError!m.Vec3 {
    return switch (idx.get(zoir)) {
        .array_literal => |range| blk: {
            if (range.len != 3) return error.InvalidInventoryFormat;
            break :blk m.Vec3.init(
                try zoirAsFloat(zoir, range.at(0)),
                try zoirAsFloat(zoir, range.at(1)),
                try zoirAsFloat(zoir, range.at(2)),
            );
        },
        else => error.InvalidInventoryFormat,
    };
}

fn transformDir(mat: m.Mat4, v: m.Vec3) m.Vec3 {
    const r = mat.mulVec4(m.Vec4.fromVec3(v, 0.0));
    return m.Vec3.init(r.x, r.y, r.z);
}

fn transformQuad(q: eval.WorldQuad, mount: m.Mat4) eval.WorldQuad {
    var out = q;
    const c = mount.transformPoint(m.Vec3.init(q.center_kind.x, q.center_kind.y, q.center_kind.z));
    out.center_kind.x = c.x;
    out.center_kind.y = c.y;
    out.center_kind.z = c.z;
    const u = transformDir(mount, m.Vec3.init(q.axis_u.x, q.axis_u.y, q.axis_u.z));
    const v = transformDir(mount, m.Vec3.init(q.axis_v.x, q.axis_v.y, q.axis_v.z));
    out.axis_u.x = u.x;
    out.axis_u.y = u.y;
    out.axis_u.z = u.z;
    out.axis_v.x = v.x;
    out.axis_v.y = v.y;
    out.axis_v.z = v.z;
    return out;
}

/// Ray vs oriented bounding box (transformed into item's local space).
/// Returns hit distance along `ray_dir` (in world metres) or null.
pub fn rayObbIntersect(
    ray_origin: m.Vec3,
    ray_dir: m.Vec3,
    item_world: m.Mat4,
    scale: f32,
    hitbox_offset: m.Vec3,
    hitbox_half: m.Vec3,
    pad: f32,
) ?f32 {
    const safe_scale = @max(scale, 0.01);
    const inv_scale = 1.0 / safe_scale;
    const inv_rigid = item_world.inverseRigid();
    const ro = inv_rigid.transformPoint(ray_origin).scale(inv_scale);
    const rd = inv_rigid.transformDir(ray_dir).scale(inv_scale);

    const ext = m.Vec3.init(hitbox_half.x + pad, hitbox_half.y + pad, hitbox_half.z + pad);
    const bmin = hitbox_offset.sub(ext);
    const bmax = hitbox_offset.add(ext);

    var tmin: f32 = 0.0;
    var tmax: f32 = 1e9;

    inline for (.{ "x", "y", "z" }) |axis| {
        const o = @field(ro, axis);
        const d = @field(rd, axis);
        const mn = @field(bmin, axis);
        const mx = @field(bmax, axis);
        if (@abs(d) < 1e-6) {
            if (o < mn or o > mx) return null;
        } else {
            const inv_d = 1.0 / d;
            var t1 = (mn - o) * inv_d;
            var t2 = (mx - o) * inv_d;
            if (t1 > t2) {
                const tmp = t1;
                t1 = t2;
                t2 = tmp;
            }
            tmin = @max(tmin, t1);
            tmax = @min(tmax, t2);
            if (tmin > tmax) return null;
        }
    }
    return tmin;
}

pub fn viewportRay(cam: CameraBasis, logical_w: f32, logical_h: f32, probe_x: f32, probe_y: f32) m.Vec3 {
    const safe_w = @max(logical_w, 1.0);
    const safe_h = @max(logical_h, 1.0);
    const aspect = safe_w / safe_h;
    const ndc_x = (probe_x / safe_w) * 2.0 - 1.0;
    const ndc_y = 1.0 - (probe_y / safe_h) * 2.0;
    return cam.fwd
        .add(cam.right.scale(ndc_x * aspect * cam.fov_tan))
        .add(cam.up.scale(ndc_y * cam.fov_tan))
        .normalize();
}

pub const Inventory = struct {
    gpa: Allocator,
    save_path: ?[]u8 = null,
    inv_path: ?[]u8 = null,
    equipped_id: ?[]u8 = null,
    items: std.ArrayList(Item) = .empty,

    // Batched static mesh buffers uploaded to Renderer once per model load/reload
    batched_vertices: std.ArrayList(mesh_gen.Vertex) = .empty,
    batched_indices: std.ArrayList(u32) = .empty,
    total_nodes: u32 = 0,
    total_mats: u32 = 0,
    mesh_dirty: bool = false,

    // Per-frame evaluated GPU buffers
    node_gpus: std.ArrayList(eval.NodeGpu) = .empty,
    mat_gpus: std.ArrayList(eval.MatGpu) = .empty,
    scratch_frame: eval.FrameState,
    scratch_state: state_mod.StateStore,

    // Persistence & live-fabrication sync
    last_saved_hash: u64 = 0,
    drain_autosave_accum: f32 = 0.0,
    dirty: bool = false,

    pub fn init(gpa: Allocator) Inventory {
        return .{
            .gpa = gpa,
            .scratch_frame = eval.FrameState.init(gpa),
            .scratch_state = state_mod.StateStore.init(gpa),
        };
    }

    pub fn deinit(self: *Inventory) void {
        self.clearItems();
        self.items.deinit(self.gpa);
        if (self.equipped_id) |id| self.gpa.free(id);
        if (self.save_path) |p| self.gpa.free(p);
        if (self.inv_path) |p| self.gpa.free(p);
        self.batched_vertices.deinit(self.gpa);
        self.batched_indices.deinit(self.gpa);
        self.node_gpus.deinit(self.gpa);
        self.mat_gpus.deinit(self.gpa);
        self.scratch_frame.deinit();
        self.scratch_state.deinit();
    }

    pub fn clearItems(self: *Inventory) void {
        for (self.items.items) |*it| it.deinit(self.gpa);
        self.items.clearRetainingCapacity();
        if (self.equipped_id) |id| {
            self.gpa.free(id);
            self.equipped_id = null;
        }
        self.batched_vertices.clearRetainingCapacity();
        self.batched_indices.clearRetainingCapacity();
        self.node_gpus.clearRetainingCapacity();
        self.mat_gpus.clearRetainingCapacity();
        self.total_nodes = 0;
        self.total_mats = 0;
        self.mesh_dirty = true;
    }

    pub fn configureSavePath(self: *Inventory, save_path: []const u8) Allocator.Error!void {
        if (self.save_path) |p| self.gpa.free(p);
        if (self.inv_path) |p| self.gpa.free(p);
        self.save_path = try self.gpa.dupe(u8, save_path);
        self.inv_path = try resolveInventoryPath(self.gpa, save_path);
    }

    pub fn findIndexById(self: *const Inventory, id: []const u8) ?usize {
        if (id.len == 0) return null;
        for (self.items.items, 0..) |*it, idx| {
            if (std.mem.eql(u8, it.id, id)) return idx;
        }
        return null;
    }

    pub fn equippedIndex(self: *const Inventory) ?usize {
        const eid = self.equipped_id orelse return null;
        const idx = self.findIndexById(eid) orelse return null;
        if (self.items.items[idx].location != .inventory) return null;
        return idx;
    }

    pub fn equippedItem(self: *const Inventory) ?*const Item {
        const idx = self.equippedIndex() orelse return null;
        return &self.items.items[idx];
    }

    pub fn carriedCount(self: *const Inventory) usize {
        var n: usize = 0;
        for (self.items.items) |*it| {
            if (it.location == .inventory) n += 1;
        }
        return n;
    }

    pub fn serializeAlloc(self: *const Inventory) Allocator.Error![]u8 {
        var aw: Io.Writer.Allocating = .init(self.gpa);
        defer aw.deinit();
        const w = &aw.writer;

        w.writeAll(".{\n    .version = 1,\n    .equipped_id = ") catch return error.OutOfMemory;
        writeZonString(w, self.equipped_id orelse "") catch return error.OutOfMemory;
        w.writeAll(",\n") catch return error.OutOfMemory;

        if (self.items.items.len == 0) {
            w.writeAll("    .items = .{},\n}\n") catch return error.OutOfMemory;
            return aw.toOwnedSlice();
        }

        w.writeAll("    .items = .{\n") catch return error.OutOfMemory;
        for (self.items.items) |*it| {
            w.writeAll("        .{\n") catch return error.OutOfMemory;
            w.writeAll("            .id = ") catch return error.OutOfMemory;
            writeZonString(w, it.id) catch return error.OutOfMemory;
            w.writeAll(",\n            .name = ") catch return error.OutOfMemory;
            writeZonString(w, it.name) catch return error.OutOfMemory;
            w.writeAll(",\n            .description = ") catch return error.OutOfMemory;
            writeZonString(w, it.description) catch return error.OutOfMemory;
            w.print(",\n            .rarity = .{s},\n", .{it.rarity.name()}) catch return error.OutOfMemory;
            w.writeAll("            .model = ") catch return error.OutOfMemory;
            writeZonString(w, it.model) catch return error.OutOfMemory;
            w.print(",\n            .location = .{s},\n", .{it.location.name()}) catch return error.OutOfMemory;
            w.writeAll("            .scene = ") catch return error.OutOfMemory;
            writeZonString(w, it.scene) catch return error.OutOfMemory;
            w.print(",\n            .pos = .{{ {d:.4}, {d:.4}, {d:.4} }},\n", .{ it.pos.x, it.pos.y, it.pos.z }) catch return error.OutOfMemory;
            w.print("            .rot = .{{ {d:.3}, {d:.3}, {d:.3} }},\n", .{ it.rot.x, it.rot.y, it.rot.z }) catch return error.OutOfMemory;
            w.print("            .scale = {d:.4},\n", .{it.scale}) catch return error.OutOfMemory;
            w.print("            .hitbox = .{{ {d:.4}, {d:.4}, {d:.4} }},\n", .{ it.hitbox.x, it.hitbox.y, it.hitbox.z }) catch return error.OutOfMemory;
            w.print("            .hitbox_offset = .{{ {d:.4}, {d:.4}, {d:.4} }},\n", .{ it.hitbox_offset.x, it.hitbox_offset.y, it.hitbox_offset.z }) catch return error.OutOfMemory;
            w.print("            .solid = {s},\n", .{if (it.solid) "true" else "false"}) catch return error.OutOfMemory;
            w.print("            .carryable = {s},\n", .{if (it.carryable) "true" else "false"}) catch return error.OutOfMemory;
            w.print("            .equippable = {s},\n", .{if (it.equippable) "true" else "false"}) catch return error.OutOfMemory;
            w.print("            .hold_pos = .{{ {d:.4}, {d:.4}, {d:.4} }},\n", .{ it.hold_pos.x, it.hold_pos.y, it.hold_pos.z }) catch return error.OutOfMemory;
            w.print("            .hold_rot = .{{ {d:.3}, {d:.3}, {d:.3} }},\n", .{ it.hold_rot.x, it.hold_rot.y, it.hold_rot.z }) catch return error.OutOfMemory;
            w.print("            .mass_kg = {d:.3},\n", .{it.mass_kg}) catch return error.OutOfMemory;
            w.print("            .has_power = {s},\n", .{if (it.has_power) "true" else "false"}) catch return error.OutOfMemory;
            w.print("            .powered_on = {s},\n", .{if (it.powered_on) "true" else "false"}) catch return error.OutOfMemory;
            w.print("            .battery = {d:.5},\n", .{m.clamp(it.battery, 0.0, 1.0)}) catch return error.OutOfMemory;
            w.print("            .battery_drain = {d:.6},\n", .{@max(it.battery_drain, 0.0)}) catch return error.OutOfMemory;
            w.print("            .rechargeable = {s},\n", .{if (it.rechargeable) "true" else "false"}) catch return error.OutOfMemory;
            w.print("            .has_light = {s},\n", .{if (it.has_light) "true" else "false"}) catch return error.OutOfMemory;
            w.print("            .light_offset = .{{ {d:.4}, {d:.4}, {d:.4} }},\n", .{ it.light_offset.x, it.light_offset.y, it.light_offset.z }) catch return error.OutOfMemory;
            w.print("            .light_dir = .{{ {d:.4}, {d:.4}, {d:.4} }},\n", .{ it.light_dir.x, it.light_dir.y, it.light_dir.z }) catch return error.OutOfMemory;
            w.print("            .light_color = .{{ {d:.4}, {d:.4}, {d:.4} }},\n", .{ it.light_color.x, it.light_color.y, it.light_color.z }) catch return error.OutOfMemory;
            w.print("            .light_intensity = {d:.3},\n", .{it.light_intensity}) catch return error.OutOfMemory;
            w.print("            .light_range = {d:.3},\n", .{it.light_range}) catch return error.OutOfMemory;
            w.print("            .light_inner_deg = {d:.2},\n", .{it.light_inner_deg}) catch return error.OutOfMemory;
            w.print("            .light_outer_deg = {d:.2},\n", .{it.light_outer_deg}) catch return error.OutOfMemory;
            w.writeAll("        },\n") catch return error.OutOfMemory;
        }
        w.writeAll("    },\n}\n") catch return error.OutOfMemory;
        return aw.toOwnedSlice();
    }

    pub fn parseInto(self: *Inventory, source: [:0]const u8) ParseError!void {
        var ast = try Ast.parse(self.gpa, source, .{ .mode = .zon });
        defer ast.deinit(self.gpa);
        if (ast.errors.len > 0) return error.InvalidInventorySyntax;

        var zoir = try ZonGen.generate(self.gpa, ast, .{ .parse_str_lits = true });
        defer zoir.deinit(self.gpa);
        if (zoir.hasCompileErrors()) return error.InvalidInventorySyntax;

        const root = Zoir.Node.Index.root;
        const st = switch (root.get(&zoir)) {
            .struct_literal => |s| s,
            .empty_literal => {
                self.clearItems();
                return;
            },
            else => return error.InvalidInventoryFormat,
        };

        var parsed_items: std.ArrayList(Item) = .empty;
        errdefer {
            for (parsed_items.items) |*it| it.deinit(self.gpa);
            parsed_items.deinit(self.gpa);
        }
        var parsed_eq: ?[]u8 = null;
        errdefer if (parsed_eq) |p| self.gpa.free(p);

        for (st.names, 0..) |nm, i| {
            const fname = nm.get(&zoir);
            const vidx = st.vals.at(@intCast(i));
            if (std.mem.eql(u8, fname, "equipped_id")) {
                const s = try zoirAsString(&zoir, vidx);
                if (parsed_eq) |old| self.gpa.free(old);
                parsed_eq = if (s.len > 0) try self.gpa.dupe(u8, s) else null;
            } else if (std.mem.eql(u8, fname, "items")) {
                switch (vidx.get(&zoir)) {
                    .empty_literal => {},
                    .array_literal => |arr| {
                        for (0..arr.len) |ii| {
                            const elem = arr.at(@intCast(ii));
                            const ist = switch (elem.get(&zoir)) {
                                .struct_literal => |s| s,
                                else => return error.InvalidInventoryFormat,
                            };
                            var item = Item{
                                .id = try self.gpa.dupe(u8, ""),
                                .name = try self.gpa.dupe(u8, "Custom Object"),
                                .description = try self.gpa.dupe(u8, ""),
                                .model = try self.gpa.dupe(u8, ""),
                                .scene = try self.gpa.dupe(u8, ""),
                            };
                            errdefer item.deinit(self.gpa);

                            for (ist.names, 0..) |inm, j| {
                                const ifname = inm.get(&zoir);
                                const iv = ist.vals.at(@intCast(j));
                                if (std.mem.eql(u8, ifname, "id")) {
                                    self.gpa.free(item.id);
                                    item.id = try self.gpa.dupe(u8, try zoirAsString(&zoir, iv));
                                } else if (std.mem.eql(u8, ifname, "name")) {
                                    self.gpa.free(item.name);
                                    item.name = try self.gpa.dupe(u8, try zoirAsString(&zoir, iv));
                                } else if (std.mem.eql(u8, ifname, "description")) {
                                    self.gpa.free(item.description);
                                    item.description = try self.gpa.dupe(u8, try zoirAsString(&zoir, iv));
                                } else if (std.mem.eql(u8, ifname, "rarity")) {
                                    item.rarity = Rarity.parse(try zoirAsEnumName(&zoir, iv));
                                } else if (std.mem.eql(u8, ifname, "model")) {
                                    self.gpa.free(item.model);
                                    item.model = try self.gpa.dupe(u8, try zoirAsString(&zoir, iv));
                                } else if (std.mem.eql(u8, ifname, "location")) {
                                    item.location = Location.parse(try zoirAsEnumName(&zoir, iv));
                                } else if (std.mem.eql(u8, ifname, "scene")) {
                                    self.gpa.free(item.scene);
                                    item.scene = try self.gpa.dupe(u8, try zoirAsString(&zoir, iv));
                                } else if (std.mem.eql(u8, ifname, "pos")) {
                                    item.pos = try zoirAsVec3(&zoir, iv);
                                } else if (std.mem.eql(u8, ifname, "rot")) {
                                    item.rot = try zoirAsVec3(&zoir, iv);
                                } else if (std.mem.eql(u8, ifname, "scale")) {
                                    item.scale = @max(try zoirAsFloat(&zoir, iv), 0.01);
                                } else if (std.mem.eql(u8, ifname, "hitbox")) {
                                    item.hitbox = try zoirAsVec3(&zoir, iv);
                                } else if (std.mem.eql(u8, ifname, "hitbox_offset")) {
                                    item.hitbox_offset = try zoirAsVec3(&zoir, iv);
                                } else if (std.mem.eql(u8, ifname, "solid")) {
                                    item.solid = try zoirAsBool(&zoir, iv);
                                } else if (std.mem.eql(u8, ifname, "carryable")) {
                                    item.carryable = try zoirAsBool(&zoir, iv);
                                } else if (std.mem.eql(u8, ifname, "equippable")) {
                                    item.equippable = try zoirAsBool(&zoir, iv);
                                } else if (std.mem.eql(u8, ifname, "hold_pos")) {
                                    item.hold_pos = try zoirAsVec3(&zoir, iv);
                                } else if (std.mem.eql(u8, ifname, "hold_rot")) {
                                    item.hold_rot = try zoirAsVec3(&zoir, iv);
                                } else if (std.mem.eql(u8, ifname, "mass_kg")) {
                                    item.mass_kg = @max(try zoirAsFloat(&zoir, iv), 0.01);
                                } else if (std.mem.eql(u8, ifname, "has_power")) {
                                    item.has_power = try zoirAsBool(&zoir, iv);
                                } else if (std.mem.eql(u8, ifname, "powered_on")) {
                                    item.powered_on = try zoirAsBool(&zoir, iv);
                                } else if (std.mem.eql(u8, ifname, "battery")) {
                                    item.battery = m.clamp(try zoirAsFloat(&zoir, iv), 0.0, 1.0);
                                } else if (std.mem.eql(u8, ifname, "battery_drain")) {
                                    item.battery_drain = @max(try zoirAsFloat(&zoir, iv), 0.0);
                                } else if (std.mem.eql(u8, ifname, "rechargeable")) {
                                    item.rechargeable = try zoirAsBool(&zoir, iv);
                                } else if (std.mem.eql(u8, ifname, "has_light")) {
                                    item.has_light = try zoirAsBool(&zoir, iv);
                                } else if (std.mem.eql(u8, ifname, "light_offset")) {
                                    item.light_offset = try zoirAsVec3(&zoir, iv);
                                } else if (std.mem.eql(u8, ifname, "light_dir")) {
                                    item.light_dir = try zoirAsVec3(&zoir, iv);
                                } else if (std.mem.eql(u8, ifname, "light_color")) {
                                    item.light_color = try zoirAsVec3(&zoir, iv);
                                } else if (std.mem.eql(u8, ifname, "light_intensity")) {
                                    item.light_intensity = @max(try zoirAsFloat(&zoir, iv), 0.0);
                                } else if (std.mem.eql(u8, ifname, "light_range")) {
                                    item.light_range = @max(try zoirAsFloat(&zoir, iv), 0.5);
                                } else if (std.mem.eql(u8, ifname, "light_inner_deg")) {
                                    item.light_inner_deg = m.clamp(try zoirAsFloat(&zoir, iv), 1.0, 175.0);
                                } else if (std.mem.eql(u8, ifname, "light_outer_deg")) {
                                    item.light_outer_deg = m.clamp(try zoirAsFloat(&zoir, iv), 2.0, 179.0);
                                }
                            }

                            if (item.id.len == 0) {
                                self.gpa.free(item.id);
                                item.id = try std.fmt.allocPrint(self.gpa, "item_{d}", .{ii});
                            }
                            if (item.battery <= 0.0001 and item.has_power) {
                                item.powered_on = false;
                            }
                            try parsed_items.append(self.gpa, item);
                        }
                    },
                    else => return error.InvalidInventoryFormat,
                }
            }
        }

        self.clearItems();
        self.items.deinit(self.gpa);
        self.items = parsed_items;
        self.equipped_id = parsed_eq;
        self.mesh_dirty = true;
    }

    /// Load inventory manifest from disk and compile all custom `.dfs` item models.
    /// Returns `false` cleanly if the inventory file does not exist yet.
    pub fn loadFromDisk(self: *Inventory, io: Io) !bool {
        const path = self.inv_path orelse return false;
        const src = Io.Dir.cwd().readFileAllocOptions(
            io,
            path,
            self.gpa,
            .limited(2 * 1024 * 1024),
            .of(u8),
            0,
        ) catch |err| switch (err) {
            error.FileNotFound => return false,
            else => return err,
        };
        defer self.gpa.free(src);

        const h = std.hash.Wyhash.hash(0, src);
        try self.parseInto(src);
        self.last_saved_hash = h;
        self.dirty = false;
        self.loadAllModels(io);
        return true;
    }

    /// Check whether the inventory file on disk changed externally (e.g. an AI fabricated a new item).
    /// Returns `true` if reloaded with new content.
    pub fn reloadIfExternallyChanged(self: *Inventory, io: Io) bool {
        const path = self.inv_path orelse return false;
        const src = Io.Dir.cwd().readFileAllocOptions(
            io,
            path,
            self.gpa,
            .limited(2 * 1024 * 1024),
            .of(u8),
            0,
        ) catch return false;
        defer self.gpa.free(src);

        const h = std.hash.Wyhash.hash(0, src);
        if (h == self.last_saved_hash) return false;

        self.parseInto(src) catch |err| {
            std.debug.print("space: warning: external inventory reload failed: {s}\n", .{@errorName(err)});
            return false;
        };
        self.last_saved_hash = h;
        self.dirty = false;
        self.loadAllModels(io);
        return true;
    }

    /// Atomically persist the inventory manifest to `<stem>_inventory.zon`.
    pub fn saveToDisk(self: *Inventory, io: Io) !void {
        const path = self.inv_path orelse return;
        const bytes = try self.serializeAlloc();
        defer self.gpa.free(bytes);

        var atomic_file = try Io.Dir.cwd().createFileAtomic(io, path, .{
            .make_path = true,
            .replace = true,
        });
        defer atomic_file.deinit(io);

        try atomic_file.file.writeStreamingAll(io, bytes);
        try atomic_file.replace(io);
        self.last_saved_hash = std.hash.Wyhash.hash(0, bytes);
        self.dirty = false;
        self.drain_autosave_accum = 0.0;
    }

    /// Load & compile every item's custom `.dfs` model from the save folder and rebuild the batched GPU mesh.
    pub fn loadAllModels(self: *Inventory, io: Io) void {
        const sp = self.save_path orelse "";
        for (self.items.items) |*it| {
            if (it.loaded_comp) |*c| {
                c.deinit();
                it.loaded_comp = null;
            }
            if (it.loaded_scene) |*s| {
                s.deinit();
                it.loaded_scene = null;
            }
            if (it.load_error) |e| {
                self.gpa.free(e);
                it.load_error = null;
            }
            if (it.model.len == 0) continue;

            const resolved = resolveModelPath(self.gpa, sp, it.model) catch continue;
            defer self.gpa.free(resolved);

            const src = Io.Dir.cwd().readFileAllocOptions(
                io,
                resolved,
                self.gpa,
                .limited(4 * 1024 * 1024),
                .of(u8),
                0,
            ) catch |err| {
                it.load_error = std.fmt.allocPrint(self.gpa, "model missing: {s} ({s})", .{ it.model, @errorName(err) }) catch null;
                continue;
            };
            defer self.gpa.free(src);

            var parsed = dfs_parser.parseScene(self.gpa, src, std.fs.path.basename(resolved)) catch |err| {
                it.load_error = std.fmt.allocPrint(self.gpa, "parse error ({s})", .{@errorName(err)}) catch null;
                continue;
            };
            var sc = switch (parsed) {
                .ok => |s| s,
                .err => |*e| {
                    defer e.deinit();
                    it.load_error = self.gpa.dupe(u8, e.diag.message) catch null;
                    continue;
                },
            };

            const comp = eval.compileWorkspace(self.gpa, &sc) catch |err| {
                sc.deinit();
                it.load_error = std.fmt.allocPrint(self.gpa, "compile error ({s})", .{@errorName(err)}) catch null;
                continue;
            };

            // Auto-derive hitbox from mesh bounds if omitted in the inventory manifest
            if (it.hitbox.lenSq() < 1e-6 and comp.vertices.len > 0) {
                var scratch = eval.FrameState.init(self.gpa);
                defer scratch.deinit();
                const dummy_cam = CameraBasis{
                    .pos = m.Vec3.zero,
                    .right = m.Vec3.init(1, 0, 0),
                    .up = m.Vec3.init(0, 1, 0),
                    .fwd = m.Vec3.init(0, 0, -1),
                    .fov_deg = 60.0,
                    .fov_tan = 0.57735,
                };
                scratch.evaluate(&sc, &comp, null, dummy_cam, 0.0) catch {};
                var mn = m.Vec3.init(1e9, 1e9, 1e9);
                var mx = m.Vec3.init(-1e9, -1e9, -1e9);
                for (comp.vertices) |v| {
                    const ni: usize = @intFromFloat(@max(v.ids[0], 0.0));
                    const p_local = m.Vec3.init(v.pos[0], v.pos[1], v.pos[2]);
                    const wp = if (ni < scratch.world_mats.items.len)
                        scratch.world_mats.items[ni].transformPoint(p_local)
                    else
                        p_local;
                    mn.x = @min(mn.x, wp.x);
                    mn.y = @min(mn.y, wp.y);
                    mn.z = @min(mn.z, wp.z);
                    mx.x = @max(mx.x, wp.x);
                    mx.y = @max(mx.y, wp.y);
                    mx.z = @max(mx.z, wp.z);
                }
                if (mx.x > mn.x) {
                    it.hitbox = mx.sub(mn).scale(0.5);
                    it.hitbox_offset = mn.add(mx).scale(0.5);
                }
            }

            it.loaded_scene = sc;
            it.loaded_comp = comp;
        }
        self.rebuildBatchedMesh() catch {};
    }

    pub fn rebuildBatchedMesh(self: *Inventory) Allocator.Error!void {
        self.batched_vertices.clearRetainingCapacity();
        self.batched_indices.clearRetainingCapacity();
        self.total_nodes = 0;
        self.total_mats = 0;

        for (self.items.items) |*it| {
            it.node_offset = self.total_nodes;
            it.mat_offset = self.total_mats;
            const sc = &(it.loaded_scene orelse {
                it.node_count = 0;
                it.mat_count = 0;
                continue;
            });
            const comp = &(it.loaded_comp orelse {
                it.node_count = 0;
                it.mat_count = 0;
                continue;
            });

            const node_off = self.total_nodes;
            const mat_off = self.total_mats;
            const vert_off: u32 = @intCast(self.batched_vertices.items.len);
            const node_off_f: f32 = @floatFromInt(node_off);
            const mat_off_f: f32 = @floatFromInt(mat_off);

            try self.batched_vertices.ensureUnusedCapacity(self.gpa, comp.vertices.len);
            for (comp.vertices) |v| {
                var nv = v;
                nv.ids[0] += node_off_f;
                nv.ids[1] += mat_off_f;
                self.batched_vertices.appendAssumeCapacity(nv);
            }
            try self.batched_indices.ensureUnusedCapacity(self.gpa, comp.indices.len);
            for (comp.indices) |ix| {
                self.batched_indices.appendAssumeCapacity(ix + vert_off);
            }

            it.node_count = @intCast(@max(comp.runtime_nodes.len, 1));
            it.mat_count = @intCast(@max(sc.materials.len, 1));
            self.total_nodes += it.node_count;
            self.total_mats += it.mat_count;
        }

        self.mesh_dirty = true;
    }

    /// Advance battery drain on all powered items.
    pub fn step(self: *Inventory, dt: f32) StepResult {
        var res = StepResult{};
        var any_draining = false;

        for (self.items.items, 0..) |*it, idx| {
            if (!it.has_power or !it.powered_on) continue;
            if (it.battery_drain > 0.0) {
                any_draining = true;
                it.battery = @max(0.0, it.battery - it.battery_drain * dt);
                self.dirty = true;
                if (it.battery <= 0.0001) {
                    it.battery = 0.0;
                    it.powered_on = false;
                    res.depleted_item_idx = idx;
                    res.should_autosave = true;
                }
            }
        }

        if (any_draining) {
            self.drain_autosave_accum += dt;
            if (self.drain_autosave_accum >= AUTOSAVE_INTERVAL_SEC) {
                self.drain_autosave_accum = 0.0;
                res.should_autosave = true;
            }
        }
        return res;
    }

    pub fn pickupItem(self: *Inventory, idx: usize) bool {
        if (idx >= self.items.items.len) return false;
        var it = &self.items.items[idx];
        if (it.location != .world or !it.carryable) return false;
        it.location = .inventory;
        it.visible_world = false;
        self.dirty = true;
        return true;
    }

    pub fn equipItem(self: *Inventory, idx: usize) bool {
        if (idx >= self.items.items.len) return false;
        const it = &self.items.items[idx];
        if (it.location != .inventory or !it.equippable) return false;
        if (self.equipped_id) |old| self.gpa.free(old);
        self.equipped_id = self.gpa.dupe(u8, it.id) catch null;
        self.dirty = true;
        return true;
    }

    pub fn unequip(self: *Inventory) void {
        if (self.equipped_id) |old| {
            self.gpa.free(old);
            self.equipped_id = null;
            self.dirty = true;
        }
    }

    pub fn toggleItemPower(self: *Inventory, idx: usize) ToggleResult {
        if (idx >= self.items.items.len) return .no_equipped;
        var it = &self.items.items[idx];
        if (!it.has_power) return .not_powerable;
        if (it.powered_on) {
            it.powered_on = false;
            self.dirty = true;
            return .turned_off;
        }
        if (it.battery <= 0.0001) {
            it.powered_on = false;
            return .battery_depleted;
        }
        it.powered_on = true;
        self.dirty = true;
        return .turned_on;
    }

    pub fn toggleEquippedPower(self: *Inventory) ToggleResult {
        const idx = self.equippedIndex() orelse return .no_equipped;
        return self.toggleItemPower(idx);
    }

    pub fn placeItem(
        self: *Inventory,
        idx: usize,
        scene_basename: []const u8,
        local_pos: m.Vec3,
        local_rot_deg: m.Vec3,
    ) bool {
        if (idx >= self.items.items.len) return false;
        var it = &self.items.items[idx];
        if (it.location != .inventory) return false;

        if (self.equipped_id) |eid| {
            if (std.mem.eql(u8, eid, it.id)) {
                self.gpa.free(eid);
                self.equipped_id = null;
            }
        }
        const dup_scene = self.gpa.dupe(u8, scene_basename) catch return false;
        self.gpa.free(it.scene);
        it.scene = dup_scene;
        it.location = .world;
        it.pos = local_pos;
        it.rot = local_rot_deg;
        self.dirty = true;
        return true;
    }

    pub fn dropItem(
        self: *Inventory,
        idx: usize,
        scene_basename: []const u8,
        local_pos: m.Vec3,
        local_yaw_deg: f32,
    ) bool {
        if (idx >= self.items.items.len) return false;
        const it = &self.items.items[idx];
        const bottom_off = (it.hitbox_offset.y - it.hitbox.y) * it.scale;
        return self.placeItem(
            idx,
            scene_basename,
            m.Vec3.init(local_pos.x, local_pos.y - bottom_off, local_pos.z),
            m.Vec3.init(0.0, local_yaw_deg, 0.0),
        );
    }

    /// Raycast from the cursor/crosshair into scene geometry AND visible world items to compute
    /// an oriented, surface-flush placement preview for `item_idx`.
    pub fn computeSurfacePlacement(
        self: *const Inventory,
        item_idx: usize,
        scene: *const model.Scene,
        comp: *const eval.CompiledWorkspace,
        world_mats: []const m.Mat4,
        cam: CameraBasis,
        logical_w: f32,
        logical_h: f32,
        probe_x: f32,
        probe_y: f32,
        yaw_deg: f32,
        tilt_deg: f32,
    ) PlacementTarget {
        if (item_idx >= self.items.items.len) return .{};
        const it = &self.items.items[item_idx];
        const ray_dir = viewportRay(cam, logical_w, logical_h, probe_x, probe_y);

        var best_pos = m.Vec3.zero;
        var best_normal = m.Vec3.up;
        var best_dist: f32 = MAX_PLACE_RAY_DISTANCE + 1.0;
        var has_hit = false;

        if (eval.raycastScene(scene, comp, world_mats, cam.pos, ray_dir, MAX_PLACE_RAY_DISTANCE)) |hit| {
            best_pos = hit.pos;
            best_normal = hit.normal;
            best_dist = hit.distance;
            has_hit = true;
        }

        // Also allow placing on top of other visible placed world items
        for (self.items.items, 0..) |*other, oidx| {
            if (oidx == item_idx or other.location != .world or !other.visible_world) continue;
            if (rayObbIntersect(cam.pos, ray_dir, other.last_world, other.scale, other.hitbox_offset, other.effectiveHitbox(), 0.0)) |t| {
                if (t >= 0.08 and t < best_dist) {
                    const hit_p = cam.pos.add(ray_dir.scale(t));
                    const local_p = other.last_world.inverseRigid().transformPoint(hit_p).scale(1.0 / @max(other.scale, 0.01)).sub(other.hitbox_offset);
                    const ext = other.effectiveHitbox();
                    const nx = local_p.x / @max(ext.x, 1e-4);
                    const ny = local_p.y / @max(ext.y, 1e-4);
                    const nz = local_p.z / @max(ext.z, 1e-4);
                    const ln = if (@abs(ny) >= @abs(nx) and @abs(ny) >= @abs(nz))
                        m.Vec3.init(0, if (ny >= 0) 1 else -1, 0)
                    else if (@abs(nx) >= @abs(nz))
                        m.Vec3.init(if (nx >= 0) 1 else -1, 0, 0)
                    else
                        m.Vec3.init(0, 0, if (nz >= 0) 1 else -1);
                    best_pos = hit_p;
                    best_normal = other.last_world.transformDir(ln).normalize();
                    best_dist = t;
                    has_hit = true;
                }
            }
        }

        if (!has_hit) return .{};

        const world_rot = m.Vec3.init(tilt_deg, yaw_deg, 0.0);
        const world_pos = computeFlushPlacementOrigin(
            best_pos,
            best_normal,
            world_rot,
            it.scale,
            it.hitbox_offset,
            it.effectiveHitbox(),
        );
        return .{
            .has_hit = true,
            .in_range = best_dist <= MAX_PLACE_DISTANCE,
            .hit_pos = best_pos,
            .hit_normal = best_normal,
            .distance = best_dist,
            .world_pos = world_pos,
            .world_rot = world_rot,
        };
    }

    pub fn currentEquippedHandMatrix(
        self: *const Inventory,
        item_idx: usize,
        cam: CameraBasis,
        avatar_world_opt: ?m.Mat4,
        walk_phase: f32,
        walk_amount: f32,
        third_person: bool,
        scene_time: f32,
    ) m.Mat4 {
        if (item_idx >= self.items.items.len) return m.Mat4.identity;
        const it = &self.items.items[item_idx];
        if (third_person) {
            if (avatar_world_opt) |aw| {
                return computeThirdPersonHoldMatrix(it, aw, cam);
            }
        }
        return computeFirstPersonHoldMatrix(it, cam, walk_phase, walk_amount, scene_time);
    }

    /// Resolve a scene basename (host or any ready stitched add-on) to its current world mount transform.
    pub fn sceneMountTransform(
        current_scene_path: ?[]const u8,
        links: *const addon_mod.LinkSet,
        scene_name: []const u8,
    ) ?m.Mat4 {
        if (scene_name.len == 0) return null;
        if (current_scene_path) |cp| {
            if (std.mem.eql(u8, std.fs.path.basename(cp), scene_name)) {
                return m.Mat4.identity;
            }
        }
        for (links.links.items) |*l| {
            if (l.stage != .ready or l.resident or l.path.len == 0) continue;
            if (std.mem.eql(u8, std.fs.path.basename(l.path), scene_name)) {
                return l.world;
            }
        }
        return null;
    }

    /// Determine which room (host or stitched add-on) contains a world XZ point so drops persist in that room's frame.
    pub fn sceneFrameAt(
        current_scene_path: ?[]const u8,
        links: *const addon_mod.LinkSet,
        x: f32,
        z: f32,
        boarded: bool,
    ) struct { scene_name: []const u8, mount: m.Mat4 } {
        const scope = links.scopeAt(x, z, boarded);
        if (scope.len > 0) {
            if (links.find(scope)) |li| {
                const l = &links.links.items[li];
                if (l.stage == .ready and !l.resident and l.path.len > 0) {
                    return .{
                        .scene_name = std.fs.path.basename(l.path),
                        .mount = l.world,
                    };
                }
            }
        }
        const host_name = if (current_scene_path) |cp| std.fs.path.basename(cp) else "spaceship.dfs";
        return .{ .scene_name = host_name, .mount = m.Mat4.identity };
    }

    fn computeFirstPersonHoldMatrix(it: *const Item, cam: CameraBasis, walk_phase: f32, walk_amount: f32, scene_time: f32) m.Mat4 {
        const bob_x = @cos(walk_phase) * 0.010 * walk_amount;
        const bob_y = @abs(@sin(walk_phase)) * 0.012 * walk_amount + @sin(scene_time * 1.9) * 0.0025;
        const hold_pos = cam.pos
            .add(cam.right.scale(it.hold_pos.x + bob_x))
            .add(cam.up.scale(it.hold_pos.y + bob_y))
            .add(cam.fwd.scale(-it.hold_pos.z));
        // Camera-aligned basis: local +X = cam.right, +Y = cam.up, -Z = cam.fwd (+Z = -cam.fwd)
        const cam_basis_mat = m.Mat4{
            .cols = .{
                m.Vec4.fromVec3(cam.right, 0.0),
                m.Vec4.fromVec3(cam.up, 0.0),
                m.Vec4.fromVec3(cam.fwd.neg(), 0.0),
                m.Vec4.fromVec3(hold_pos, 1.0),
            },
        };
        const local_adj = m.Mat4.fromTRS(m.Vec3.zero, it.hold_rot, m.Vec3.init(it.scale, it.scale, it.scale));
        return cam_basis_mat.mul(local_adj);
    }

    fn computeThirdPersonHoldMatrix(it: *const Item, avatar_world: m.Mat4, cam: CameraBasis) m.Mat4 {
        // Attach near the crew avatar's right hand, aimed roughly where the player looks
        const hand_world = avatar_world.transformPoint(m.Vec3.init(0.28, 1.05, -0.26));
        const basis = m.Mat4{
            .cols = .{
                m.Vec4.fromVec3(cam.right, 0.0),
                m.Vec4.fromVec3(cam.up, 0.0),
                m.Vec4.fromVec3(cam.fwd.neg(), 0.0),
                m.Vec4.fromVec3(hand_world, 1.0),
            },
        };
        return basis.mul(m.Mat4.fromTRS(m.Vec3.zero, m.Vec3.zero, m.Vec3.init(it.scale, it.scale, it.scale)));
    }

    /// Evaluate all custom 3D items for rendering, appending world quads and active spotlights into `frame_state`.
    /// When `anim_opt` is active, overrides the animating item's world matrix smoothly from hand to placed target.
    pub fn evaluateFrame(
        self: *Inventory,
        current_scene_path: ?[]const u8,
        links: *const addon_mod.LinkSet,
        cam: CameraBasis,
        avatar_world_opt: ?m.Mat4,
        walk_phase: f32,
        walk_amount: f32,
        third_person: bool,
        in_cockpit: bool,
        scene_time: f32,
        atlas_opt: ?*const FontAtlas,
        frame_state: *eval.FrameState,
    ) void {
        self.evaluateFrameEx(
            current_scene_path,
            links,
            cam,
            avatar_world_opt,
            walk_phase,
            walk_amount,
            third_person,
            in_cockpit,
            scene_time,
            atlas_opt,
            frame_state,
            null,
        );
    }

    pub fn evaluateFrameEx(
        self: *Inventory,
        current_scene_path: ?[]const u8,
        links: *const addon_mod.LinkSet,
        cam: CameraBasis,
        avatar_world_opt: ?m.Mat4,
        walk_phase: f32,
        walk_amount: f32,
        third_person: bool,
        in_cockpit: bool,
        scene_time: f32,
        atlas_opt: ?*const FontAtlas,
        frame_state: *eval.FrameState,
        anim_opt: ?*const PlacementAnim,
    ) void {
        if (self.total_nodes == 0 or self.total_mats == 0) {
            self.node_gpus.clearRetainingCapacity();
            self.mat_gpus.clearRetainingCapacity();
            for (self.items.items) |*it| it.visible_world = false;
            return;
        }

        self.node_gpus.resize(self.gpa, self.total_nodes) catch return;
        self.mat_gpus.resize(self.gpa, self.total_mats) catch return;
        const hidden_node = eval.NodeGpu.fromMat4(m.Mat4.fromTRS(m.Vec3.zero, m.Vec3.zero, m.Vec3.zero));
        for (self.node_gpus.items) |*ng| ng.* = hidden_node;
        for (self.mat_gpus.items) |*mg| mg.* = .{};

        const eq_idx = self.equippedIndex();
        var spot_count: usize = 0;

        // First pass: determine transforms & evaluate equipped item first so its spotlight takes slot 0
        for (0..2) |pass| {
            for (self.items.items, 0..) |*it, idx| {
                const is_equipped = (eq_idx != null and eq_idx.? == idx);
                if (pass == 0 and !is_equipped) continue;
                if (pass == 1 and is_equipped) continue;

                it.visible_world = false;
                var draw_mat: ?m.Mat4 = null;
                const is_animating = anim_opt != null and anim_opt.?.active and anim_opt.?.item_idx == idx;

                if (is_animating) {
                    draw_mat = evalPlacementAnimMatrix(anim_opt.?);
                } else if (is_equipped) {
                    if (third_person) {
                        if (avatar_world_opt) |aw| {
                            draw_mat = computeThirdPersonHoldMatrix(it, aw, cam);
                        }
                    } else if (!in_cockpit) {
                        draw_mat = computeFirstPersonHoldMatrix(it, cam, walk_phase, walk_amount, scene_time);
                    } else {
                        // Even inside a cockpit, keep the flashlight beam active in hand
                        draw_mat = computeFirstPersonHoldMatrix(it, cam, 0.0, 0.0, scene_time);
                    }
                } else if (it.location == .world) {
                    if (sceneMountTransform(current_scene_path, links, it.scene)) |mount| {
                        const local_trs = m.Mat4.fromTRS(it.pos, it.rot, m.Vec3.init(it.scale, it.scale, it.scale));
                        draw_mat = mount.mul(local_trs);
                        it.last_world = mount.mul(m.Mat4.fromTRS(it.pos, it.rot, m.Vec3.one));
                        it.visible_world = true;
                    }
                }

                const world_mat = draw_mat orelse continue;
                const power = it.effectivePower(scene_time);

                // Emit active spotlight into `frame_state.spot_lights`
                if (it.has_light and power > 0.001 and spot_count < eval.MAX_SPOT_LIGHTS) {
                    const lens_pos = world_mat.transformPoint(it.light_offset);
                    const beam_dir = if (is_equipped and !third_person and !is_animating) blk: {
                        const aim_pt = cam.pos.add(cam.fwd.scale(14.0));
                        const to_aim = aim_pt.sub(lens_pos);
                        break :blk if (to_aim.lenSq() > 0.01) to_aim.normalize() else cam.fwd;
                    } else blk: {
                        const ld = world_mat.transformDir(it.light_dir);
                        break :blk if (ld.lenSq() > 1e-6) ld.normalize() else m.Vec3.init(0, 0, -1);
                    };
                    // Nudge origin slightly ahead of the lens so the flashlight barrel itself doesn't blow out
                    const spot_origin = lens_pos.add(beam_dir.scale(0.05));
                    const cos_inner = @cos(math.degreesToRadians(@min(it.light_inner_deg, it.light_outer_deg - 1.0)));
                    const cos_outer = @cos(math.degreesToRadians(it.light_outer_deg));
                    frame_state.spot_lights[spot_count] = .{
                        .pos_inv_r = m.Vec4.fromVec3(spot_origin, 1.0 / @max(it.light_range, 0.5)),
                        .dir_cos_outer = m.Vec4.fromVec3(beam_dir, cos_outer),
                        .color_cos_inner = m.Vec4.fromVec3(it.light_color.scale(it.light_intensity * power), cos_inner),
                    };
                    spot_count += 1;
                }

                const sc = &(it.loaded_scene orelse continue);
                const comp = &(it.loaded_comp orelse continue);

                self.scratch_state.clear();
                self.scratch_state.setRuntime("item_on", if (it.powered_on) 1.0 else 0.0, true) catch {};
                self.scratch_state.setRuntime("item_battery", it.battery, true) catch {};
                self.scratch_state.setRuntime("item_power", power, true) catch {};
                self.scratch_state.setRuntime("item_equipped", if (is_equipped) 1.0 else 0.0, true) catch {};
                self.scratch_state.setRuntime("item_carried", if (it.location == .inventory) 1.0 else 0.0, true) catch {};

                self.scratch_frame.evaluateWithState(sc, comp, atlas_opt, cam, scene_time, &self.scratch_state) catch continue;

                const n_copy = @min(self.scratch_frame.node_gpus.items.len, it.node_count);
                for (0..n_copy) |ni| {
                    const ng = self.scratch_frame.node_gpus.items[ni];
                    const local = m.Mat4{ .cols = .{ ng.col0, ng.col1, ng.col2, ng.col3 } };
                    self.node_gpus.items[it.node_offset + ni] = eval.NodeGpu.fromMat4(world_mat.mul(local));
                }

                const m_copy = @min(self.scratch_frame.mat_gpus.items.len, it.mat_count);
                for (0..m_copy) |mi| {
                    self.mat_gpus.items[it.mat_offset + mi] = self.scratch_frame.mat_gpus.items[mi];
                }

                for (self.scratch_frame.world_quads.items) |quad| {
                    // Skip ground contact shadows when held in hand!
                    if (is_equipped and quad.center_kind.w < 0.5) continue;
                    if (frame_state.world_quads.items.len >= 24000) break;
                    frame_state.world_quads.append(frame_state.gpa, transformQuad(quad, world_mat)) catch break;
                }
            }
        }
    }

    /// Pick the closest visible world item hit by the cursor/crosshair ray (or hovered anchor fallback).
    pub fn pickHoveredWorldItem(
        self: *const Inventory,
        cam: CameraBasis,
        logical_w: f32,
        logical_h: f32,
        theme_scale: f32,
        probe_x: f32,
        probe_y: f32,
    ) ?HoveredItem {
        const ray_dir = viewportRay(cam, logical_w, logical_h, probe_x, probe_y);
        const aspect = logical_w / @max(logical_h, 1.0);
        const vp = cam.viewProj(aspect);
        const sc = m.clamp(theme_scale, 0.75, 2.2);

        var best: ?HoveredItem = null;
        for (self.items.items, 0..) |*it, idx| {
            if (it.location != .world or !it.visible_world) continue;
            const center = it.worldCenter();
            const delta = center.sub(cam.pos);
            const dist = delta.len();
            if (dist < 0.14 or dist > MAX_PICKUP_DISTANCE) continue;
            if (delta.dot(cam.fwd) <= 0.08) continue;

            const clip = vp.mulVec4(m.Vec4.fromVec3(center, 1.0));
            if (clip.w <= 0.12) continue;
            const ndc_x = clip.x / clip.w;
            const ndc_y = clip.y / clip.w;
            if (@abs(ndc_x) > 1.08 or @abs(ndc_y) > 1.08) continue;
            const ax = (ndc_x * 0.5 + 0.5) * logical_w;
            const ay = (0.5 - ndc_y * 0.5) * logical_h;

            const ray_t = rayObbIntersect(
                cam.pos,
                ray_dir,
                it.last_world,
                it.scale,
                it.hitbox_offset,
                it.effectiveHitbox(),
                0.035,
            );
            const screen_dist = std.math.hypot(probe_x - ax, probe_y - ay);
            const near_anchor = screen_dist <= (34.0 * sc);
            if (ray_t == null and !near_anchor) continue;

            const cand_dist = ray_t orelse dist;
            const better = if (best) |b|
                ((ray_t != null and !b.hit_by_ray) or (cand_dist < b.distance))
            else
                true;
            if (better) {
                best = .{
                    .item_idx = idx,
                    .distance = cand_dist,
                    .anchor_x = ax,
                    .anchor_y = ay,
                    .hit_by_ray = ray_t != null,
                };
            }
        }
        return best;
    }

    /// Push the player horizontally out of any solid visible world item's 3D hitbox.
    pub fn resolvePlayerSolidCollision(
        self: *const Inventory,
        x: f32,
        z: f32,
        floor_y: f32,
        player_radius: f32,
    ) [2]f32 {
        var px = x;
        var pz = z;
        for (self.items.items) |*it| {
            if (it.location != .world or !it.visible_world or !it.solid) continue;
            const ext = it.effectiveHitbox().scale(it.scale);
            const center = it.worldCenter();
            // Check vertical overlap with player body [floor_y + 0.10 .. floor_y + 1.65]
            const item_min_y = center.y - ext.y;
            const item_max_y = center.y + ext.y;
            if (item_max_y < floor_y + 0.12 or item_min_y > floor_y + 1.65) continue;

            // Rotated XZ bounding half-extents of the item OBB
            const c0 = it.last_world.cols[0].xyz();
            const c2 = it.last_world.cols[2].xyz();
            const hx = @abs(c0.x) * ext.x + @abs(c2.x) * ext.z + player_radius;
            const hz = @abs(c0.z) * ext.x + @abs(c2.z) * ext.z + player_radius;

            const dx = px - center.x;
            const dz = pz - center.z;
            if (@abs(dx) < hx and @abs(dz) < hz) {
                const pen_x = hx - @abs(dx);
                const pen_z = hz - @abs(dz);
                if (pen_x < pen_z) {
                    px = if (dx >= 0.0) center.x + hx else center.x - hx;
                } else {
                    pz = if (dz >= 0.0) center.z + hz else center.z - hz;
                }
            }
        }
        return .{ px, pz };
    }

    /// Support stacking dropped items on top of existing solid world items.
    pub fn worldSurfaceHeightAt(self: *const Inventory, x: f32, z: f32, base_floor_y: f32) f32 {
        var top_y = base_floor_y;
        for (self.items.items) |*it| {
            if (it.location != .world or !it.visible_world or !it.solid) continue;
            const ext = it.effectiveHitbox().scale(it.scale);
            const center = it.worldCenter();
            const c0 = it.last_world.cols[0].xyz();
            const c2 = it.last_world.cols[2].xyz();
            const hx = @abs(c0.x) * ext.x + @abs(c2.x) * ext.z;
            const hz = @abs(c0.z) * ext.x + @abs(c2.z) * ext.z;
            if (@abs(x - center.x) <= hx and @abs(z - center.z) <= hz) {
                top_y = @max(top_y, center.y + ext.y);
            }
        }
        return top_y;
    }
};

test "resolveInventoryPath and resolveModelPath stay in save folder" {
    const gpa = std.testing.allocator;

    const p1 = try resolveInventoryPath(gpa, "/home/nate/.space/save.zon");
    defer gpa.free(p1);
    try std.testing.expectEqualStrings("/home/nate/.space/save_inventory.zon", p1);

    const p2 = try resolveInventoryPath(gpa, "/home/nate/.space/slot2.zon");
    defer gpa.free(p2);
    try std.testing.expectEqualStrings("/home/nate/.space/slot2_inventory.zon", p2);

    const mp = try resolveModelPath(gpa, "/home/nate/.space/save.zon", "items/torch.dfs");
    defer gpa.free(mp);
    try std.testing.expectEqualStrings("/home/nate/.space/items/torch.dfs", mp);
}

test "inventory save/load roundtrip, custom dfs model loading, battery drain, and hitbox" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    var rand_bytes: [8]u8 = undefined;
    io.random(&rand_bytes);
    const tmp_dir = try std.fmt.allocPrint(gpa, "/tmp/space_inv_test_{s}", .{
        std.fmt.hex(std.mem.readInt(u64, &rand_bytes, .little)),
    });
    defer gpa.free(tmp_dir);
    defer Io.Dir.cwd().deleteTree(io, tmp_dir) catch {};

    const save_path = try std.fs.path.join(gpa, &.{ tmp_dir, "save.zon" });
    defer gpa.free(save_path);
    const item_model_path = try std.fs.path.join(gpa, &.{ tmp_dir, "items", "test_torch.dfs" });
    defer gpa.free(item_model_path);

    // Write a tiny custom DFS item model into the temporary save folder
    {
        var af = try Io.Dir.cwd().createFileAtomic(io, item_model_path, .{ .make_path = true, .replace = true });
        defer af.deinit(io);
        try af.file.writeStreamingAll(io,
            \\.{
            \\    .space = 1,
            \\    .name = "Test Torch",
            \\    .vars = .{ .item_on = 0.0, .item_battery = 1.0, .item_power = 0.0 },
            \\    .materials = .{
            \\        .body = .{ .albedo = .{ 0.2, 0.2, 0.24 }, .roughness = 0.4, .metallic = 0.7 },
            \\        .lens = .{ .albedo = .{ 0.9, 0.9, 0.8 }, .emission = "[3.0, 2.8, 2.2] * item_power" },
            \\    },
            \\    .nodes = .{
            \\        .{ .shape = .{ .cylinder = .{ .r = 0.03, .h = 0.22, .sides = 12 } }, .pos = .{ 0, 0.03, 0 }, .rot = .{ 90, 0, 0 }, .material = .body },
            \\        .{ .shape = .{ .cylinder = .{ .r = 0.025, .h = 0.01, .sides = 12 } }, .pos = .{ 0, 0.03, -0.11 }, .rot = .{ 90, 0, 0 }, .material = .lens },
            \\    },
            \\}
        );
        try af.replace(io);
    }

    var inv1 = Inventory.init(gpa);
    defer inv1.deinit();
    try inv1.configureSavePath(save_path);

    const manifest =
        \\.{
        \\    .version = 1,
        \\    .equipped_id = "",
        \\    .items = .{
        \\        .{
        \\            .id = "test_torch_1",
        \\            .name = "Test Torch",
        \\            .description = "Non-rechargeable test torch",
        \\            .rarity = .rare,
        \\            .model = "items/test_torch.dfs",
        \\            .location = .world,
        \\            .scene = "deck_a.dfs",
        \\            .pos = .{ -9.5, 0.24, -2.2 },
        \\            .rot = .{ 0.0, 0.0, 0.0 },
        \\            .has_power = true,
        \\            .powered_on = false,
        \\            .battery = 0.5,
        \\            .battery_drain = 0.25,
        \\            .rechargeable = false,
        \\            .has_light = true,
        \\        },
        \\    },
        \\}
    ;
    try inv1.parseInto(manifest);
    inv1.loadAllModels(io);
    try std.testing.expectEqual(@as(usize, 1), inv1.items.items.len);
    try std.testing.expect(inv1.items.items[0].loaded_comp != null);
    try std.testing.expect(inv1.batched_vertices.items.len > 0);
    // Auto-derived hitbox from mesh AABB should be non-zero
    try std.testing.expect(inv1.items.items[0].hitbox.z > 0.08);

    // Ray-OBB hitbox picking should hit at world position (-9.5, 0.27, -2.2)
    inv1.items.items[0].last_world = m.Mat4.fromTRS(m.Vec3.init(-9.5, 0.24, -2.2), m.Vec3.zero, m.Vec3.one);
    inv1.items.items[0].visible_world = true;
    const hit = rayObbIntersect(
        m.Vec3.init(-9.5, 0.27, -1.0),
        m.Vec3.init(0, 0, -1),
        inv1.items.items[0].last_world,
        1.0,
        inv1.items.items[0].hitbox_offset,
        inv1.items.items[0].effectiveHitbox(),
        0.02,
    );
    try std.testing.expect(hit != null);
    try std.testing.expect(hit.? > 0.8 and hit.? < 1.3);

    // Pickup -> Equip -> Turn On -> Drain to depletion (no recharge)
    try std.testing.expect(inv1.pickupItem(0));
    try std.testing.expect(inv1.equipItem(0));
    try std.testing.expectEqual(ToggleResult.turned_on, inv1.toggleEquippedPower());
    const s1 = inv1.step(1.0);
    try std.testing.expectEqual(@as(?usize, null), s1.depleted_item_idx);
    try std.testing.expectApproxEqAbs(@as(f32, 0.25), inv1.items.items[0].battery, 1e-4);

    const s2 = inv1.step(1.5);
    try std.testing.expectEqual(@as(?usize, 0), s2.depleted_item_idx);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), inv1.items.items[0].battery, 1e-5);
    try std.testing.expect(!inv1.items.items[0].powered_on);
    try std.testing.expectEqual(ToggleResult.battery_depleted, inv1.toggleEquippedPower());

    // Save and reload in a fresh Inventory instance
    try inv1.saveToDisk(io);
    var inv2 = Inventory.init(gpa);
    defer inv2.deinit();
    try inv2.configureSavePath(save_path);
    try std.testing.expectEqual(true, try inv2.loadFromDisk(io));
    try std.testing.expectEqual(@as(usize, 1), inv2.items.items.len);
    try std.testing.expectEqual(Location.inventory, inv2.items.items[0].location);
    try std.testing.expectEqual(@as(?usize, 0), inv2.equippedIndex());
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), inv2.items.items[0].battery, 1e-5);
    try std.testing.expect(!inv2.items.items[0].rechargeable);
}

test "solid world item hitbox pushes player horizontally" {
    const gpa = std.testing.allocator;
    var inv = Inventory.init(gpa);
    defer inv.deinit();

    try inv.parseInto(
        \\.{
        \\    .version = 1,
        \\    .equipped_id = "",
        \\    .items = .{
        \\        .{
        \\            .id = "crate_1",
        \\            .name = "Heavy Crate",
        \\            .model = "",
        \\            .location = .world,
        \\            .scene = "deck_a.dfs",
        \\            .pos = .{ 2.0, 0.0, 2.0 },
        \\            .hitbox = .{ 0.5, 0.5, 0.5 },
        \\            .hitbox_offset = .{ 0.0, 0.5, 0.0 },
        \\            .solid = true,
        \\        },
        \\    },
        \\}
    );
    inv.items.items[0].last_world = m.Mat4.fromTRS(m.Vec3.init(2.0, 0.0, 2.0), m.Vec3.zero, m.Vec3.one);
    inv.items.items[0].visible_world = true;

    const pushed = inv.resolvePlayerSolidCollision(2.6, 2.0, 0.0, 0.30);
    try std.testing.expectApproxEqAbs(@as(f32, 2.8), pushed[0], 1e-4);
    try std.testing.expectApproxEqAbs(@as(f32, 2.0), pushed[1], 1e-4);
}

test "equipped powered flashlight emits active spotlight and shuts off when depleted" {
    const gpa = std.testing.allocator;
    var inv = Inventory.init(gpa);
    defer inv.deinit();

    try inv.parseInto(
        \\.{
        \\    .version = 1,
        \\    .equipped_id = "spot_torch",
        \\    .items = .{
        \\        .{
        \\            .id = "spot_torch",
        \\            .name = "Spot Torch",
        \\            .model = "",
        \\            .location = .inventory,
        \\            .scene = "deck_a.dfs",
        \\            .has_power = true,
        \\            .powered_on = true,
        \\            .battery = 0.8,
        \\            .battery_drain = 0.01,
        \\            .rechargeable = false,
        \\            .has_light = true,
        \\            .light_intensity = 4.5,
        \\            .light_range = 18.0,
        \\        },
        \\    },
        \\}
    );
    // Give it a dummy non-empty node/mat budget so evaluateFrame runs
    inv.total_nodes = 1;
    inv.total_mats = 1;

    var links = addon_mod.LinkSet.init(gpa);
    defer links.deinit();
    var fs = eval.FrameState.init(gpa);
    defer fs.deinit();
    const cam = CameraBasis{
        .pos = m.Vec3.init(-9.5, 1.58, -1.0),
        .right = m.Vec3.init(1, 0, 0),
        .up = m.Vec3.init(0, 1, 0),
        .fwd = m.Vec3.init(0, 0, -1),
        .fov_deg = 60.0,
        .fov_tan = 0.57735,
    };

    inv.evaluateFrame("workspaces/deck_a.dfs", &links, cam, null, 0.0, 0.0, false, false, 1.0, null, &fs);
    try std.testing.expect(fs.spot_lights[0].color_cos_inner.x > 1.0);
    try std.testing.expect(fs.spot_lights[0].pos_inv_r.w > 0.01);

    // Drain battery completely -> spotlight turns off
    _ = inv.step(100.0);
    fs.spot_lights = @splat(.{});
    inv.evaluateFrame("workspaces/deck_a.dfs", &links, cam, null, 0.0, 0.0, false, false, 2.0, null, &fs);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), fs.spot_lights[0].color_cos_inner.x, 1e-5);
}

test "place flashlight on cabin countertop next to sink, rotate on both axes, and reject when too far" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    const cabin_src = try Io.Dir.cwd().readFileAllocOptions(
        io,
        "workspaces/cabin.dfs",
        gpa,
        .limited(4 * 1024 * 1024),
        .of(u8),
        0,
    );
    defer gpa.free(cabin_src);

    var parsed = try dfs_parser.parseScene(gpa, cabin_src, "cabin.dfs");
    var sc = switch (parsed) {
        .ok => |s| s,
        .err => |*e| {
            e.deinit();
            return error.InvalidInventoryFormat;
        },
    };
    defer sc.deinit();

    var comp = try eval.compileWorkspace(gpa, &sc);
    defer comp.deinit();

    var fs = eval.FrameState.init(gpa);
    defer fs.deinit();

    // Stand in the cabin aisle looking directly at the walnut countertop next to the sink:
    // Countertop top surface in cabin.dfs is y = 0.88, x = 0.56..1.22, z = -3.65..-1.65 (sink at z = -3.25).
    const counter_spot = m.Vec3.init(0.84, 0.88, -2.78);
    const close_eye = m.Vec3.init(0.18, 1.58, -2.65);
    const close_pose = cam_mod.Pose.fromLookAt(close_eye, counter_spot, 60.0);
    const close_cam = cam_mod.poseToBasis(close_pose);
    try fs.evaluate(&sc, &comp, null, close_cam, 0.0);

    var inv = Inventory.init(gpa);
    defer inv.deinit();
    try inv.parseInto(
        \\.{
        \\    .version = 1,
        \\    .equipped_id = "fl_cabin_test",
        \\    .items = .{
        \\        .{
        \\            .id = "fl_cabin_test",
        \\            .name = "Lumina-IX Sintered Flashlight",
        \\            .rarity = .rare,
        \\            .model = "",
        \\            .location = .inventory,
        \\            .scene = "cabin.dfs",
        \\            .hitbox = .{ 0.048, 0.046, 0.150 },
        \\            .hitbox_offset = .{ 0.0, 0.045, -0.005 },
        \\            .has_power = true,
        \\            .powered_on = true,
        \\            .battery = 1.0,
        \\            .has_light = true,
        \\        },
        \\    },
        \\}
    );

    // 1. Aiming at the walnut countertop next to the sink from the cabin aisle -> valid in-range hit at y ≈ 0.88!
    const flat_target = inv.computeSurfacePlacement(
        0,
        &sc,
        &comp,
        fs.world_mats.items,
        close_cam,
        1280.0,
        720.0,
        640.0,
        360.0,
        45.0,
        0.0,
    );
    try std.testing.expect(flat_target.has_hit);
    try std.testing.expect(flat_target.in_range);
    try std.testing.expectApproxEqAbs(@as(f32, 0.88), flat_target.hit_pos.y, 0.02);
    try std.testing.expect(flat_target.hit_normal.y > 0.95);
    try std.testing.expectApproxEqAbs(@as(f32, 0.88), flat_target.world_pos.y, 0.02);

    // 2. Shift+scroll tilts 90 degrees onto orthogonal axis (flashlight standing upright on its tailcap):
    //    origin lifts cleanly so tailcap rests flush on y = 0.88 without sinking into the counter!
    const upright_target = inv.computeSurfacePlacement(
        0,
        &sc,
        &comp,
        fs.world_mats.items,
        close_cam,
        1280.0,
        720.0,
        640.0,
        360.0,
        45.0,
        90.0,
    );
    try std.testing.expect(upright_target.has_hit);
    try std.testing.expect(upright_target.in_range);
    try std.testing.expect(upright_target.world_pos.y > 0.88 + 0.13);

    // 3. Standing at the cabin entry aiming straight down the open aisle at the far wall (~4.3m > MAX_PLACE_DISTANCE = 3.2m) -> rejected!
    const far_eye = m.Vec3.init(0.18, 1.58, -0.30);
    const far_wall = m.Vec3.init(0.18, 1.20, -4.60);
    const far_pose = cam_mod.Pose.fromLookAt(far_eye, far_wall, 60.0);
    const far_cam = cam_mod.poseToBasis(far_pose);
    const far_target = inv.computeSurfacePlacement(
        0,
        &sc,
        &comp,
        fs.world_mats.items,
        far_cam,
        1280.0,
        720.0,
        640.0,
        360.0,
        45.0,
        0.0,
    );
    try std.testing.expect(far_target.has_hit);
    try std.testing.expect(far_target.distance > MAX_PLACE_DISTANCE);
    try std.testing.expect(!far_target.in_range);

    // 4. Smooth placement animation interpolates from hand pose to countertop pose cleanly
    const hand_mat = inv.currentEquippedHandMatrix(0, close_cam, null, 0.0, 0.0, false, 0.0);
    var anim = PlacementAnim{
        .active = true,
        .item_idx = 0,
        .elapsed = 0.0,
        .duration = PLACE_ANIM_DURATION,
        .start_pos = hand_mat.cols[3].xyz(),
        .start_rot = hand_mat,
        .end_pos = flat_target.world_pos,
        .end_rot_deg = flat_target.world_rot,
        .end_rot = m.Mat4.fromTRS(m.Vec3.zero, flat_target.world_rot, m.Vec3.one),
        .scale = 1.0,
    };
    const m0 = evalPlacementAnimMatrix(&anim);
    try std.testing.expectApproxEqAbs(anim.start_pos.x, m0.cols[3].x, 1e-4);
    anim.elapsed = PLACE_ANIM_DURATION * 0.5;
    const m_mid = evalPlacementAnimMatrix(&anim);
    try std.testing.expect(m_mid.cols[3].y > @min(anim.start_pos.y, anim.end_pos.y));
    anim.elapsed = PLACE_ANIM_DURATION;
    const m1 = evalPlacementAnimMatrix(&anim);
    try std.testing.expectApproxEqAbs(flat_target.world_pos.x, m1.cols[3].x, 1e-4);
    try std.testing.expectApproxEqAbs(flat_target.world_pos.y, m1.cols[3].y, 1e-4);
    try std.testing.expectApproxEqAbs(flat_target.world_pos.z, m1.cols[3].z, 1e-4);

    // 5. Stitched cabin mount roundtrip (e.g. cabin mounted rotated 90 deg in corridor)
    const cabin_mount = m.Mat4.fromTRS(m.Vec3.init(-2.4, 0.0, -4.5), m.Vec3.init(0.0, 90.0, 0.0), m.Vec3.one);
    const inv_mount = cabin_mount.inverseRigid();
    const local_rot = extractEulerDeg(inv_mount.mul(anim.end_rot));
    const recon = cabin_mount.mul(m.Mat4.fromTRS(m.Vec3.zero, local_rot, m.Vec3.one));
    const orig_fwd = anim.end_rot.transformDir(m.Vec3.init(0, 0, -1)).normalize();
    const recon_fwd = recon.transformDir(m.Vec3.init(0, 0, -1)).normalize();
    try std.testing.expect(orig_fwd.dot(recon_fwd) > 0.999);

    // 6. Commit placement onto cabin countertop and confirm state
    try std.testing.expect(inv.placeItem(0, "cabin.dfs", flat_target.world_pos, flat_target.world_rot));
    try std.testing.expectEqual(Location.world, inv.items.items[0].location);
    try std.testing.expectEqual(@as(?usize, null), inv.equippedIndex());
    try std.testing.expectEqualStrings("cabin.dfs", inv.items.items[0].scene);
    try std.testing.expectApproxEqAbs(@as(f32, 0.88), inv.items.items[0].pos.y, 0.02);
}

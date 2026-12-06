const std = @import("std");
const math = std.math;

pub const Vec2 = extern struct {
    x: f32 = 0,
    y: f32 = 0,

    pub fn init(x: f32, y: f32) Vec2 {
        return .{ .x = x, .y = y };
    }
    pub fn add(a: Vec2, b: Vec2) Vec2 {
        return .{ .x = a.x + b.x, .y = a.y + b.y };
    }
    pub fn sub(a: Vec2, b: Vec2) Vec2 {
        return .{ .x = a.x - b.x, .y = a.y - b.y };
    }
    pub fn scale(a: Vec2, s: f32) Vec2 {
        return .{ .x = a.x * s, .y = a.y * s };
    }
};

pub const Vec3 = extern struct {
    x: f32 = 0,
    y: f32 = 0,
    z: f32 = 0,

    pub const zero = Vec3{ .x = 0, .y = 0, .z = 0 };
    pub const one = Vec3{ .x = 1, .y = 1, .z = 1 };
    pub const up = Vec3{ .x = 0, .y = 1, .z = 0 };

    pub fn init(x: f32, y: f32, z: f32) Vec3 {
        return .{ .x = x, .y = y, .z = z };
    }

    pub fn add(a: Vec3, b: Vec3) Vec3 {
        return .{ .x = a.x + b.x, .y = a.y + b.y, .z = a.z + b.z };
    }

    pub fn sub(a: Vec3, b: Vec3) Vec3 {
        return .{ .x = a.x - b.x, .y = a.y - b.y, .z = a.z - b.z };
    }

    pub fn mul(a: Vec3, b: Vec3) Vec3 {
        return .{ .x = a.x * b.x, .y = a.y * b.y, .z = a.z * b.z };
    }

    pub fn scale(a: Vec3, s: f32) Vec3 {
        return .{ .x = a.x * s, .y = a.y * s, .z = a.z * s };
    }

    pub fn neg(a: Vec3) Vec3 {
        return .{ .x = -a.x, .y = -a.y, .z = -a.z };
    }

    pub fn dot(a: Vec3, b: Vec3) f32 {
        return a.x * b.x + a.y * b.y + a.z * b.z;
    }

    pub fn cross(a: Vec3, b: Vec3) Vec3 {
        return .{
            .x = a.y * b.z - a.z * b.y,
            .y = a.z * b.x - a.x * b.z,
            .z = a.x * b.y - a.y * b.x,
        };
    }

    pub fn lenSq(a: Vec3) f32 {
        return a.dot(a);
    }

    pub fn len(a: Vec3) f32 {
        return @sqrt(a.lenSq());
    }

    pub fn normalize(a: Vec3) Vec3 {
        const l = a.len();
        if (l < 1e-6) return .{ .x = 0, .y = 1, .z = 0 };
        return a.scale(1.0 / l);
    }

    pub fn lerp(a: Vec3, b: Vec3, t: f32) Vec3 {
        return .{
            .x = a.x + (b.x - a.x) * t,
            .y = a.y + (b.y - a.y) * t,
            .z = a.z + (b.z - a.z) * t,
        };
    }
};

pub const Vec4 = extern struct {
    x: f32 = 0,
    y: f32 = 0,
    z: f32 = 0,
    w: f32 = 0,

    pub fn init(x: f32, y: f32, z: f32, w: f32) Vec4 {
        return .{ .x = x, .y = y, .z = z, .w = w };
    }

    pub fn fromVec3(v: Vec3, w: f32) Vec4 {
        return .{ .x = v.x, .y = v.y, .z = v.z, .w = w };
    }

    pub fn xyz(v: Vec4) Vec3 {
        return .{ .x = v.x, .y = v.y, .z = v.z };
    }

    pub fn withAlpha(c: Vec4, a: f32) Vec4 {
        return .{ .x = c.x, .y = c.y, .z = c.z, .w = a };
    }

    pub fn lerp(a: Vec4, b: Vec4, t: f32) Vec4 {
        return .{
            .x = a.x + (b.x - a.x) * t,
            .y = a.y + (b.y - a.y) * t,
            .z = a.z + (b.z - a.z) * t,
            .w = a.w + (b.w - a.w) * t,
        };
    }
};

/// Column-major 4x4 matrix matching GLSL `mat4` / `vec4[4]`.
pub const Mat4 = extern struct {
    cols: [4]Vec4 = .{
        Vec4.init(1, 0, 0, 0),
        Vec4.init(0, 1, 0, 0),
        Vec4.init(0, 0, 1, 0),
        Vec4.init(0, 0, 0, 1),
    },

    pub const identity = Mat4{};

    pub fn mulVec4(m: Mat4, v: Vec4) Vec4 {
        return .{
            .x = m.cols[0].x * v.x + m.cols[1].x * v.y + m.cols[2].x * v.z + m.cols[3].x * v.w,
            .y = m.cols[0].y * v.x + m.cols[1].y * v.y + m.cols[2].y * v.z + m.cols[3].y * v.w,
            .z = m.cols[0].z * v.x + m.cols[1].z * v.y + m.cols[2].z * v.z + m.cols[3].z * v.w,
            .w = m.cols[0].w * v.x + m.cols[1].w * v.y + m.cols[2].w * v.z + m.cols[3].w * v.w,
        };
    }

    pub fn mul(a: Mat4, b: Mat4) Mat4 {
        return .{
            .cols = .{
                a.mulVec4(b.cols[0]),
                a.mulVec4(b.cols[1]),
                a.mulVec4(b.cols[2]),
                a.mulVec4(b.cols[3]),
            },
        };
    }

    pub fn transformPoint(m: Mat4, p: Vec3) Vec3 {
        const r = m.mulVec4(Vec4.fromVec3(p, 1.0));
        return Vec3.init(r.x, r.y, r.z);
    }

    pub fn transformDir(m: Mat4, d: Vec3) Vec3 {
        const r = m.mulVec4(Vec4.fromVec3(d, 0.0));
        return Vec3.init(r.x, r.y, r.z);
    }

    /// Exact inverse of a rigid transform (orthonormal rotation + translation, unit scale).
    pub fn inverseRigid(m: Mat4) Mat4 {
        const r0 = m.cols[0].xyz();
        const r1 = m.cols[1].xyz();
        const r2 = m.cols[2].xyz();
        const t = m.cols[3].xyz();
        return .{
            .cols = .{
                Vec4.init(r0.x, r1.x, r2.x, 0.0),
                Vec4.init(r0.y, r1.y, r2.y, 0.0),
                Vec4.init(r0.z, r1.z, r2.z, 0.0),
                Vec4.init(-r0.dot(t), -r1.dot(t), -r2.dot(t), 1.0),
            },
        };
    }

    /// Forward TRS: T * Rz * Ry * Rx * S (Euler angles in degrees).
    pub fn fromTRS(pos: Vec3, rot_deg: Vec3, scl: Vec3) Mat4 {
        const rx = math.degreesToRadians(rot_deg.x);
        const ry = math.degreesToRadians(rot_deg.y);
        const rz = math.degreesToRadians(rot_deg.z);
        const cx = @cos(rx);
        const sx = @sin(rx);
        const cy = @cos(ry);
        const sy = @sin(ry);
        const cz = @cos(rz);
        const sz = @sin(rz);

        // Columns of R = Rz * Ry * Rx, scaled by scl
        const c0 = Vec3.init(cy * cz, cy * sz, -sy).scale(scl.x);
        const c1 = Vec3.init(sx * sy * cz - cx * sz, sx * sy * sz + cx * cz, sx * cy).scale(scl.y);
        const c2 = Vec3.init(cx * sy * cz + sx * sz, cx * sy * sz - sx * cz, cx * cy).scale(scl.z);

        return .{
            .cols = .{
                Vec4.fromVec3(c0, 0.0),
                Vec4.fromVec3(c1, 0.0),
                Vec4.fromVec3(c2, 0.0),
                Vec4.fromVec3(pos, 1.0),
            },
        };
    }

    /// Right-handed camera view matrix looking from `eye` toward `target`.
    pub fn lookAt(eye: Vec3, target: Vec3, up_hint: Vec3) Mat4 {
        const fwd = target.sub(eye).normalize();
        const safe_up = if (@abs(fwd.dot(up_hint)) > 0.995)
            Vec3.init(0, 0, if (fwd.y > 0) 1.0 else -1.0)
        else
            up_hint;
        const s = fwd.cross(safe_up).normalize();
        const u = s.cross(fwd).normalize();

        return .{
            .cols = .{
                Vec4.init(s.x, u.x, -fwd.x, 0.0),
                Vec4.init(s.y, u.y, -fwd.y, 0.0),
                Vec4.init(s.z, u.z, -fwd.z, 0.0),
                Vec4.init(-s.dot(eye), -u.dot(eye), fwd.dot(eye), 1.0),
            },
        };
    }

    /// Right-handed OpenGL [-1..+1] perspective projection.
    pub fn perspective(fov_y_deg: f32, aspect: f32, z_near: f32, z_far: f32) Mat4 {
        const fov_rad = math.degreesToRadians(clamp(fov_y_deg, 12.0, 120.0));
        const f = 1.0 / @tan(fov_rad * 0.5);
        const safe_aspect = @max(aspect, 0.05);
        const nf = 1.0 / (z_near - z_far);
        return .{
            .cols = .{
                Vec4.init(f / safe_aspect, 0.0, 0.0, 0.0),
                Vec4.init(0.0, f, 0.0, 0.0),
                Vec4.init(0.0, 0.0, (z_far + z_near) * nf, -1.0),
                Vec4.init(0.0, 0.0, (2.0 * z_far * z_near) * nf, 0.0),
            },
        };
    }
};

pub fn clamp(x: f32, lo: f32, hi: f32) f32 {
    return @max(lo, @min(hi, x));
}

pub fn lerp(a: f32, b: f32, t: f32) f32 {
    return a + (b - a) * t;
}

pub fn smoothstep(edge0: f32, edge1: f32, x: f32) f32 {
    const t = clamp((x - edge0) / (edge1 - edge0), 0.0, 1.0);
    return t * t * (3.0 - 2.0 * t);
}

test "vec3 and mat4 perspective clip depth" {
    const view = Mat4.lookAt(Vec3.init(0, 1, 5), Vec3.init(0, 1, 0), Vec3.up);
    const proj = Mat4.perspective(60.0, 16.0 / 9.0, 0.1, 100.0);
    const vp = proj.mul(view);

    const near_pt = vp.mulVec4(Vec4.init(0, 1, 4.9, 1.0));
    try std.testing.expectApproxEqAbs(@as(f32, -1.0), near_pt.z / near_pt.w, 1e-4);

    const mid_pt = vp.mulVec4(Vec4.init(0, 1, 0.0, 1.0));
    const mid_ndc = mid_pt.z / mid_pt.w;
    try std.testing.expect(mid_ndc > -1.0 and mid_ndc < 1.0);
}

test "mat4 fromTRS orthonormal rotation" {
    const trs = Mat4.fromTRS(Vec3.init(2, 3, -4), Vec3.init(25, -40, 15), Vec3.one);
    const c0 = trs.cols[0].xyz();
    const c1 = trs.cols[1].xyz();
    const c2 = trs.cols[2].xyz();
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), c0.len(), 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), c1.len(), 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), c2.len(), 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), c0.dot(c1), 1e-5);
}

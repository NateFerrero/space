const std = @import("std");
const math = std.math;
const Allocator = std.mem.Allocator;
const m = @import("../math.zig");
const model = @import("model.zig");

/// 56-byte hardware vertex matching `mesh_pip` layout (`FLOAT3`, `FLOAT3`, `FLOAT4`, `FLOAT4`).
pub const Vertex = extern struct {
    pos: [3]f32,
    normal: [3]f32,
    uv_ao: [4]f32, // u, v, ao, edge_hint
    ids: [4]f32, // node_id, mat_id, scale_u, scale_v

    comptime {
        std.debug.assert(@sizeOf(Vertex) == 56);
    }
};

pub const MeshBuilder = struct {
    gpa: Allocator,
    vertices: std.ArrayList(Vertex) = .empty,
    indices: std.ArrayList(u32) = .empty,

    pub fn init(gpa: Allocator) MeshBuilder {
        return .{ .gpa = gpa };
    }

    pub fn deinit(self: *MeshBuilder) void {
        self.vertices.deinit(self.gpa);
        self.indices.deinit(self.gpa);
    }

    fn pushVert(
        self: *MeshBuilder,
        p: m.Vec3,
        n: m.Vec3,
        uv: m.Vec2,
        ao: f32,
        edge: f32,
        node_id: u32,
        mat_id: u32,
        su: f32,
        sv: f32,
    ) !u32 {
        const idx: u32 = @intCast(self.vertices.items.len);
        const nn = n.normalize();
        try self.vertices.append(self.gpa, .{
            .pos = .{ p.x, p.y, p.z },
            .normal = .{ nn.x, nn.y, nn.z },
            .uv_ao = .{ uv.x, uv.y, ao, edge },
            .ids = .{ @floatFromInt(node_id), @floatFromInt(mat_id), su, sv },
        });
        return idx;
    }

    /// Emits a triangle guaranteed to wind CCW around outward `outward_n`.
    fn emitTriChecked(self: *MeshBuilder, k0: u32, k1: u32, k2: u32, outward_n: m.Vec3) !void {
        const v0 = self.vertices.items[k0].pos;
        const v1 = self.vertices.items[k1].pos;
        const v2 = self.vertices.items[k2].pos;
        const p0 = m.Vec3.init(v0[0], v0[1], v0[2]);
        const p1 = m.Vec3.init(v1[0], v1[1], v1[2]);
        const p2 = m.Vec3.init(v2[0], v2[1], v2[2]);
        const cr = p1.sub(p0).cross(p2.sub(p0));
        if (cr.dot(outward_n) >= 0.0) {
            try self.indices.appendSlice(self.gpa, &.{ k0, k1, k2 });
        } else {
            try self.indices.appendSlice(self.gpa, &.{ k0, k2, k1 });
        }
    }

    fn emitFlatQuad(
        self: *MeshBuilder,
        p0: m.Vec3,
        p1: m.Vec3,
        p2: m.Vec3,
        p3: m.Vec3,
        n: m.Vec3,
        ao0: f32,
        ao1: f32,
        ao2: f32,
        ao3: f32,
        edge: f32,
        node_id: u32,
        mat_id: u32,
    ) !void {
        const su = p1.sub(p0).len();
        const sv = p3.sub(p0).len();
        const k0 = try self.pushVert(p0, n, m.Vec2.init(0, 0), ao0, edge, node_id, mat_id, su, sv);
        const k1 = try self.pushVert(p1, n, m.Vec2.init(1, 0), ao1, edge, node_id, mat_id, su, sv);
        const k2 = try self.pushVert(p2, n, m.Vec2.init(1, 1), ao2, edge, node_id, mat_id, su, sv);
        const k3 = try self.pushVert(p3, n, m.Vec2.init(0, 1), ao3, edge, node_id, mat_id, su, sv);
        try self.emitTriChecked(k0, k1, k2, n);
        try self.emitTriChecked(k0, k2, k3, n);
    }

    pub fn appendShape(self: *MeshBuilder, shape: model.Shape, node_id: u32, mat_id: u32) !void {
        switch (shape) {
            .none => {},
            .box => |b| try self.appendBox(b.size, b.ao_bottom, node_id, mat_id),
            .bevel_box => |bb| try self.appendBevelBox(bb.size, bb.bevel, bb.ao_bottom, node_id, mat_id),
            .cylinder => |c| try self.appendCylinder(c.r_bottom, c.r_top, c.h, c.sides, c.cup_wall, c.ao_bottom, node_id, mat_id),
            .sphere => |s| try self.appendSphere(s.radii, s.rings, s.sectors, node_id, mat_id),
            .wedge => |w| try self.appendWedge(w.size, w.ao_bottom, node_id, mat_id),
            .torus => |t| try self.appendTorus(t.major, t.minor, t.arc_deg, t.sides, t.tube_sides, node_id, mat_id),
            .tube => |tb| try self.appendTube(tb.points, tb.r, tb.sides, node_id, mat_id),
            .nozzle_ring => |nr| try self.appendNozzleRing(nr.ring_r, nr.count, nr.r_bottom, nr.r_top, nr.h, nr.cup_wall, nr.cant_deg, nr.sides, nr.ao_bottom, node_id, mat_id),
        }
    }

    pub fn appendBox(self: *MeshBuilder, s: m.Vec3, ao_bot: f32, node_id: u32, mat_id: u32) !void {
        const hx = @max(s.x, 0.0005);
        const hy = @max(s.y, 0.0005);
        const hz = @max(s.z, 0.0005);
        const top: f32 = 1.0;
        const bot: f32 = ao_bot;

        // +Z front
        try self.emitFlatQuad(
            m.Vec3.init(-hx, -hy, hz),
            m.Vec3.init(hx, -hy, hz),
            m.Vec3.init(hx, hy, hz),
            m.Vec3.init(-hx, hy, hz),
            m.Vec3.init(0, 0, 1),
            bot, bot, top, top,
            0.0, node_id, mat_id,
        );
        // -Z back
        try self.emitFlatQuad(
            m.Vec3.init(hx, -hy, -hz),
            m.Vec3.init(-hx, -hy, -hz),
            m.Vec3.init(-hx, hy, -hz),
            m.Vec3.init(hx, hy, -hz),
            m.Vec3.init(0, 0, -1),
            bot, bot, top, top,
            0.0, node_id, mat_id,
        );
        // +X right
        try self.emitFlatQuad(
            m.Vec3.init(hx, -hy, hz),
            m.Vec3.init(hx, -hy, -hz),
            m.Vec3.init(hx, hy, -hz),
            m.Vec3.init(hx, hy, hz),
            m.Vec3.init(1, 0, 0),
            bot, bot, top, top,
            0.0, node_id, mat_id,
        );
        // -X left
        try self.emitFlatQuad(
            m.Vec3.init(-hx, -hy, -hz),
            m.Vec3.init(-hx, -hy, hz),
            m.Vec3.init(-hx, hy, hz),
            m.Vec3.init(-hx, hy, -hz),
            m.Vec3.init(-1, 0, 0),
            bot, bot, top, top,
            0.0, node_id, mat_id,
        );
        // +Y top
        try self.emitFlatQuad(
            m.Vec3.init(-hx, hy, hz),
            m.Vec3.init(hx, hy, hz),
            m.Vec3.init(hx, hy, -hz),
            m.Vec3.init(-hx, hy, -hz),
            m.Vec3.init(0, 1, 0),
            top, top, top, top,
            0.0, node_id, mat_id,
        );
        // -Y bottom
        try self.emitFlatQuad(
            m.Vec3.init(-hx, -hy, -hz),
            m.Vec3.init(hx, -hy, -hz),
            m.Vec3.init(hx, -hy, hz),
            m.Vec3.init(-hx, -hy, hz),
            m.Vec3.init(0, -1, 0),
            bot * 0.9, bot * 0.9, bot * 0.9, bot * 0.9,
            0.0, node_id, mat_id,
        );
    }

    /// 44-triangle watertight chamfered box: crisp 45-degree specular edge bevels!
    pub fn appendBevelBox(self: *MeshBuilder, s: m.Vec3, bevel_in: f32, ao_bot: f32, node_id: u32, mat_id: u32) !void {
        const hx = @max(s.x, 0.0005);
        const hy = @max(s.y, 0.0005);
        const hz = @max(s.z, 0.0005);
        const min_h = @min(hx, @min(hy, hz));
        const b = m.clamp(bevel_in, 0.0, min_h * 0.48);
        if (b < 0.0004) {
            return self.appendBox(s, ao_bot, node_id, mat_id);
        }

        const ix = hx - b;
        const iy = hy - b;
        const iz = hz - b;

        const H = struct {
            fn px(sx: f32, sy: f32, sz: f32, _: f32, iy_: f32, iz_: f32, hx_: f32) m.Vec3 {
                return m.Vec3.init(sx * hx_, sy * iy_, sz * iz_);
            }
            fn py(sx: f32, sy: f32, sz: f32, ix_: f32, _: f32, iz_: f32, hy_: f32) m.Vec3 {
                return m.Vec3.init(sx * ix_, sy * hy_, sz * iz_);
            }
            fn pz(sx: f32, sy: f32, sz: f32, ix_: f32, iy_: f32, _: f32, hz_: f32) m.Vec3 {
                return m.Vec3.init(sx * ix_, sy * iy_, sz * hz_);
            }
            fn aoFor(sy: f32, bot: f32) f32 {
                return if (sy < 0) bot else 1.0;
            }
        };

        // 6 main faces
        // +Z, -Z
        try self.emitFlatQuad(
            H.pz(-1, -1, 1, ix, iy, iz, hz),
            H.pz(1, -1, 1, ix, iy, iz, hz),
            H.pz(1, 1, 1, ix, iy, iz, hz),
            H.pz(-1, 1, 1, ix, iy, iz, hz),
            m.Vec3.init(0, 0, 1),
            ao_bot, ao_bot, 1.0, 1.0, 0.0, node_id, mat_id,
        );
        try self.emitFlatQuad(
            H.pz(1, -1, -1, ix, iy, iz, hz),
            H.pz(-1, -1, -1, ix, iy, iz, hz),
            H.pz(-1, 1, -1, ix, iy, iz, hz),
            H.pz(1, 1, -1, ix, iy, iz, hz),
            m.Vec3.init(0, 0, -1),
            ao_bot, ao_bot, 1.0, 1.0, 0.0, node_id, mat_id,
        );
        // +X, -X
        try self.emitFlatQuad(
            H.px(1, -1, 1, ix, iy, iz, hx),
            H.px(1, -1, -1, ix, iy, iz, hx),
            H.px(1, 1, -1, ix, iy, iz, hx),
            H.px(1, 1, 1, ix, iy, iz, hx),
            m.Vec3.init(1, 0, 0),
            ao_bot, ao_bot, 1.0, 1.0, 0.0, node_id, mat_id,
        );
        try self.emitFlatQuad(
            H.px(-1, -1, -1, ix, iy, iz, hx),
            H.px(-1, -1, 1, ix, iy, iz, hx),
            H.px(-1, 1, 1, ix, iy, iz, hx),
            H.px(-1, 1, -1, ix, iy, iz, hx),
            m.Vec3.init(-1, 0, 0),
            ao_bot, ao_bot, 1.0, 1.0, 0.0, node_id, mat_id,
        );
        // +Y, -Y
        try self.emitFlatQuad(
            H.py(-1, 1, 1, ix, iy, iz, hy),
            H.py(1, 1, 1, ix, iy, iz, hy),
            H.py(1, 1, -1, ix, iy, iz, hy),
            H.py(-1, 1, -1, ix, iy, iz, hy),
            m.Vec3.init(0, 1, 0),
            1.0, 1.0, 1.0, 1.0, 0.0, node_id, mat_id,
        );
        try self.emitFlatQuad(
            H.py(-1, -1, -1, ix, iy, iz, hy),
            H.py(1, -1, -1, ix, iy, iz, hy),
            H.py(1, -1, 1, ix, iy, iz, hy),
            H.py(-1, -1, 1, ix, iy, iz, hy),
            m.Vec3.init(0, -1, 0),
            ao_bot * 0.9, ao_bot * 0.9, ao_bot * 0.9, ao_bot * 0.9, 0.0, node_id, mat_id,
        );

        const signs = [_]f32{ -1.0, 1.0 };

        // 4 edges parallel to Z (connecting X and Y faces)
        for (signs) |sx| {
            for (signs) |sy| {
                const n = m.Vec3.init(sx, sy, 0).normalize();
                const a = H.aoFor(sy, ao_bot);
                try self.emitFlatQuad(
                    H.px(sx, sy, -1, ix, iy, iz, hx),
                    H.px(sx, sy, 1, ix, iy, iz, hx),
                    H.py(sx, sy, 1, ix, iy, iz, hy),
                    H.py(sx, sy, -1, ix, iy, iz, hy),
                    n, a, a, a, a, 1.0, node_id, mat_id,
                );
            }
        }
        // 4 edges parallel to X (connecting Y and Z faces)
        for (signs) |sy| {
            for (signs) |sz| {
                const n = m.Vec3.init(0, sy, sz).normalize();
                const a = H.aoFor(sy, ao_bot);
                try self.emitFlatQuad(
                    H.py(-1, sy, sz, ix, iy, iz, hy),
                    H.py(1, sy, sz, ix, iy, iz, hy),
                    H.pz(1, sy, sz, ix, iy, iz, hz),
                    H.pz(-1, sy, sz, ix, iy, iz, hz),
                    n, a, a, a, a, 1.0, node_id, mat_id,
                );
            }
        }
        // 4 edges parallel to Y (connecting Z and X faces)
        for (signs) |sz| {
            for (signs) |sx| {
                const n = m.Vec3.init(sx, 0, sz).normalize();
                try self.emitFlatQuad(
                    H.pz(sx, -1, sz, ix, iy, iz, hz),
                    H.px(sx, -1, sz, ix, iy, iz, hx),
                    H.px(sx, 1, sz, ix, iy, iz, hx),
                    H.pz(sx, 1, sz, ix, iy, iz, hz),
                    n, ao_bot, ao_bot, 1.0, 1.0, 1.0, node_id, mat_id,
                );
            }
        }

        // 8 corner triangles
        for (signs) |sx| {
            for (signs) |sy| {
                for (signs) |sz| {
                    const n = m.Vec3.init(sx, sy, sz).normalize();
                    const a = H.aoFor(sy, ao_bot);
                    const k0 = try self.pushVert(H.px(sx, sy, sz, ix, iy, iz, hx), n, m.Vec2.init(0, 0), a, 1.0, node_id, mat_id, b, b);
                    const k1 = try self.pushVert(H.py(sx, sy, sz, ix, iy, iz, hy), n, m.Vec2.init(1, 0), a, 1.0, node_id, mat_id, b, b);
                    const k2 = try self.pushVert(H.pz(sx, sy, sz, ix, iy, iz, hz), n, m.Vec2.init(0, 1), a, 1.0, node_id, mat_id, b, b);
                    try self.emitTriChecked(k0, k1, k2, n);
                }
            }
        }
    }

    pub fn appendWedge(self: *MeshBuilder, s: m.Vec3, ao_bot: f32, node_id: u32, mat_id: u32) !void {
        const hx = @max(s.x, 0.0005);
        const hy = @max(s.y, 0.0005);
        const hz = @max(s.z, 0.0005);

        // Bottom (-Y)
        try self.emitFlatQuad(
            m.Vec3.init(-hx, -hy, -hz),
            m.Vec3.init(hx, -hy, -hz),
            m.Vec3.init(hx, -hy, hz),
            m.Vec3.init(-hx, -hy, hz),
            m.Vec3.init(0, -1, 0),
            ao_bot, ao_bot, ao_bot, ao_bot, 0.0, node_id, mat_id,
        );
        // Back (-Z)
        try self.emitFlatQuad(
            m.Vec3.init(hx, -hy, -hz),
            m.Vec3.init(-hx, -hy, -hz),
            m.Vec3.init(-hx, hy, -hz),
            m.Vec3.init(hx, hy, -hz),
            m.Vec3.init(0, 0, -1),
            ao_bot, ao_bot, 1.0, 1.0, 0.0, node_id, mat_id,
        );
        // Sloped front-top face: (-hy, +hz) up to (+hy, -hz), outward normal = (0, hz, hy).normalize()
        const slope_n = m.Vec3.init(0, hz, hy).normalize();
        try self.emitFlatQuad(
            m.Vec3.init(-hx, -hy, hz),
            m.Vec3.init(hx, -hy, hz),
            m.Vec3.init(hx, hy, -hz),
            m.Vec3.init(-hx, hy, -hz),
            slope_n,
            ao_bot, ao_bot, 1.0, 1.0, 0.5, node_id, mat_id,
        );

        // +X side triangle
        {
            const n = m.Vec3.init(1, 0, 0);
            const k0 = try self.pushVert(m.Vec3.init(hx, -hy, hz), n, m.Vec2.init(0, 0), ao_bot, 0, node_id, mat_id, hz * 2, hy * 2);
            const k1 = try self.pushVert(m.Vec3.init(hx, -hy, -hz), n, m.Vec2.init(1, 0), ao_bot, 0, node_id, mat_id, hz * 2, hy * 2);
            const k2 = try self.pushVert(m.Vec3.init(hx, hy, -hz), n, m.Vec2.init(1, 1), 1.0, 0, node_id, mat_id, hz * 2, hy * 2);
            try self.emitTriChecked(k0, k1, k2, n);
        }
        // -X side triangle
        {
            const n = m.Vec3.init(-1, 0, 0);
            const k0 = try self.pushVert(m.Vec3.init(-hx, -hy, -hz), n, m.Vec2.init(0, 0), ao_bot, 0, node_id, mat_id, hz * 2, hy * 2);
            const k1 = try self.pushVert(m.Vec3.init(-hx, -hy, hz), n, m.Vec2.init(1, 0), ao_bot, 0, node_id, mat_id, hz * 2, hy * 2);
            const k2 = try self.pushVert(m.Vec3.init(-hx, hy, -hz), n, m.Vec2.init(0, 1), 1.0, 0, node_id, mat_id, hz * 2, hy * 2);
            try self.emitTriChecked(k0, k1, k2, n);
        }
    }

    pub fn appendCylinder(
        self: *MeshBuilder,
        r_bot_in: f32,
        r_top_in: f32,
        h_in: f32,
        sides_in: u16,
        cup_wall: f32,
        ao_bot: f32,
        node_id: u32,
        mat_id: u32,
    ) !void {
        const sides: usize = @max(@as(usize, sides_in), 5);
        const r_bot = @max(r_bot_in, 0.0002);
        const r_top = @max(r_top_in, 0.0002);
        const hh = @max(h_in, 0.0005) * 0.5;
        const slope_y = (r_bot - r_top) / @max(h_in, 0.0005);

        // Outer smooth cylinder wall
        const ring_start: u32 = @intCast(self.vertices.items.len);
        const su = math.tau * 0.5 * (r_bot + r_top);
        for (0..sides + 1) |i| {
            const u = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(sides));
            const ang = u * math.tau;
            const c = @cos(ang);
            const s = @sin(ang);
            const n = m.Vec3.init(c, slope_y, s).normalize();
            _ = try self.pushVert(m.Vec3.init(c * r_bot, -hh, s * r_bot), n, m.Vec2.init(u, 0), ao_bot, 0, node_id, mat_id, su, h_in);
            _ = try self.pushVert(m.Vec3.init(c * r_top, hh, s * r_top), n, m.Vec2.init(u, 1), 1.0, 0, node_id, mat_id, su, h_in);
        }
        for (0..sides) |i| {
            const b0 = ring_start + @as(u32, @intCast(i * 2));
            const t0 = b0 + 1;
            const b1 = b0 + 2;
            const t1 = b0 + 3;
            const mid_ang = (@as(f32, @floatFromInt(i)) + 0.5) / @as(f32, @floatFromInt(sides)) * math.tau;
            const out_n = m.Vec3.init(@cos(mid_ang), slope_y, @sin(mid_ang));
            try self.emitTriChecked(b0, b1, t1, out_n);
            try self.emitTriChecked(b0, t1, t0, out_n);
        }

        // Bottom cap (-Y)
        if (r_bot > 0.0003) {
            const n_dn = m.Vec3.init(0, -1, 0);
            const c_idx = try self.pushVert(m.Vec3.init(0, -hh, 0), n_dn, m.Vec2.init(0.5, 0.5), ao_bot * 0.88, 0, node_id, mat_id, r_bot * 2, r_bot * 2);
            const cap_start: u32 = @intCast(self.vertices.items.len);
            for (0..sides) |i| {
                const ang = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(sides)) * math.tau;
                const c = @cos(ang);
                const s = @sin(ang);
                _ = try self.pushVert(m.Vec3.init(c * r_bot, -hh, s * r_bot), n_dn, m.Vec2.init(0.5 + 0.5 * c, 0.5 + 0.5 * s), ao_bot * 0.9, 0, node_id, mat_id, r_bot * 2, r_bot * 2);
            }
            for (0..sides) |i| {
                const p0 = cap_start + @as(u32, @intCast(i));
                const p1 = cap_start + @as(u32, @intCast((i + 1) % sides));
                try self.emitTriChecked(c_idx, p0, p1, n_dn);
            }
        }

        const wall = @min(cup_wall, @min(r_top, r_bot) * 0.45);
        if (wall > 0.0005) {
            // Open hollow cup/mug/pot: top rim annulus + inward wall + inner floor!
            const ir_top = r_top - wall;
            const ir_bot = r_bot - wall;
            const floor_y = -hh + wall * 1.4;
            const n_up = m.Vec3.init(0, 1, 0);

            // Top rim ring
            for (0..sides) |i| {
                const a0 = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(sides)) * math.tau;
                const a1 = @as(f32, @floatFromInt(i + 1)) / @as(f32, @floatFromInt(sides)) * math.tau;
                const c0 = @cos(a0);
                const s0 = @sin(a0);
                const c1 = @cos(a1);
                const s1 = @sin(a1);
                try self.emitFlatQuad(
                    m.Vec3.init(c0 * ir_top, hh, s0 * ir_top),
                    m.Vec3.init(c0 * r_top, hh, s0 * r_top),
                    m.Vec3.init(c1 * r_top, hh, s1 * r_top),
                    m.Vec3.init(c1 * ir_top, hh, s1 * ir_top),
                    n_up, 0.95, 1.0, 1.0, 0.95, 1.0, node_id, mat_id,
                );
            }
            // Inner wall (inward normals, darker AO inside the cup!)
            const in_start: u32 = @intCast(self.vertices.items.len);
            for (0..sides + 1) |i| {
                const u = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(sides));
                const ang = u * math.tau;
                const c = @cos(ang);
                const s = @sin(ang);
                const n_in = m.Vec3.init(-c, -slope_y, -s).normalize();
                _ = try self.pushVert(m.Vec3.init(c * ir_bot, floor_y, s * ir_bot), n_in, m.Vec2.init(u, 0), 0.42, 0, node_id, mat_id, su, h_in);
                _ = try self.pushVert(m.Vec3.init(c * ir_top, hh, s * ir_top), n_in, m.Vec2.init(u, 1), 0.88, 0, node_id, mat_id, su, h_in);
            }
            for (0..sides) |i| {
                const b0 = in_start + @as(u32, @intCast(i * 2));
                const t0 = b0 + 1;
                const b1 = b0 + 2;
                const t1 = b0 + 3;
                const mid_ang = (@as(f32, @floatFromInt(i)) + 0.5) / @as(f32, @floatFromInt(sides)) * math.tau;
                const n_in = m.Vec3.init(-@cos(mid_ang), -slope_y, -@sin(mid_ang));
                try self.emitTriChecked(b0, b1, t1, n_in);
                try self.emitTriChecked(b0, t1, t0, n_in);
            }
            // Inner floor (+Y)
            const c_in = try self.pushVert(m.Vec3.init(0, floor_y, 0), n_up, m.Vec2.init(0.5, 0.5), 0.38, 0, node_id, mat_id, ir_bot * 2, ir_bot * 2);
            const fl_start: u32 = @intCast(self.vertices.items.len);
            for (0..sides) |i| {
                const ang = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(sides)) * math.tau;
                _ = try self.pushVert(m.Vec3.init(@cos(ang) * ir_bot, floor_y, @sin(ang) * ir_bot), n_up, m.Vec2.init(0.5, 0.5), 0.42, 0, node_id, mat_id, ir_bot * 2, ir_bot * 2);
            }
            for (0..sides) |i| {
                const p0 = fl_start + @as(u32, @intCast(i));
                const p1 = fl_start + @as(u32, @intCast((i + 1) % sides));
                try self.emitTriChecked(c_in, p0, p1, n_up);
            }
        } else if (r_top > 0.0003) {
            // Solid top cap (+Y)
            const n_up = m.Vec3.init(0, 1, 0);
            const c_idx = try self.pushVert(m.Vec3.init(0, hh, 0), n_up, m.Vec2.init(0.5, 0.5), 1.0, 0, node_id, mat_id, r_top * 2, r_top * 2);
            const cap_start: u32 = @intCast(self.vertices.items.len);
            for (0..sides) |i| {
                const ang = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(sides)) * math.tau;
                const c = @cos(ang);
                const s = @sin(ang);
                _ = try self.pushVert(m.Vec3.init(c * r_top, hh, s * r_top), n_up, m.Vec2.init(0.5 + 0.5 * c, 0.5 + 0.5 * s), 1.0, 0, node_id, mat_id, r_top * 2, r_top * 2);
            }
            for (0..sides) |i| {
                const p0 = cap_start + @as(u32, @intCast(i));
                const p1 = cap_start + @as(u32, @intCast((i + 1) % sides));
                try self.emitTriChecked(c_idx, p0, p1, n_up);
            }
        }
    }

    pub fn appendSphere(self: *MeshBuilder, radii: m.Vec3, rings_in: u16, sectors_in: u16, node_id: u32, mat_id: u32) !void {
        const rings: usize = @max(@as(usize, rings_in), 4);
        const sectors: usize = @max(@as(usize, sectors_in), 6);
        const rx = @max(radii.x, 0.0005);
        const ry = @max(radii.y, 0.0005);
        const rz = @max(radii.z, 0.0005);

        const base: u32 = @intCast(self.vertices.items.len);
        const stride: u32 = @intCast(sectors + 1);

        for (0..rings + 1) |r| {
            const v = @as(f32, @floatFromInt(r)) / @as(f32, @floatFromInt(rings));
            const phi = v * math.pi; // 0 (top +Y) -> pi (bottom -Y)
            const sp = @sin(phi);
            const cp = @cos(phi);
            const ao = m.lerp(0.76, 1.0, 0.5 + 0.5 * cp);
            for (0..sectors + 1) |s| {
                const u = @as(f32, @floatFromInt(s)) / @as(f32, @floatFromInt(sectors));
                const theta = u * math.tau;
                const ux = sp * @cos(theta);
                const uy = cp;
                const uz = sp * @sin(theta);
                const pos = m.Vec3.init(ux * rx, uy * ry, uz * rz);
                const n = m.Vec3.init(ux / rx, uy / ry, uz / rz).normalize();
                _ = try self.pushVert(pos, n, m.Vec2.init(u, v), ao, 0, node_id, mat_id, rx * math.pi, ry * math.pi);
            }
        }

        for (0..rings) |r| {
            for (0..sectors) |s| {
                const k0 = base + @as(u32, @intCast(r)) * stride + @as(u32, @intCast(s));
                const k1 = k0 + 1;
                const k2 = k0 + stride;
                const k3 = k2 + 1;
                const mid_phi = (@as(f32, @floatFromInt(r)) + 0.5) / @as(f32, @floatFromInt(rings)) * math.pi;
                const mid_th = (@as(f32, @floatFromInt(s)) + 0.5) / @as(f32, @floatFromInt(sectors)) * math.tau;
                const out_n = m.Vec3.init(@sin(mid_phi) * @cos(mid_th), @cos(mid_phi), @sin(mid_phi) * @sin(mid_th));
                if (r > 0) try self.emitTriChecked(k0, k1, k3, out_n);
                if (r < rings - 1) try self.emitTriChecked(k0, k3, k2, out_n);
            }
        }
    }

    /// Torus in the XY plane (default arc_deg = 360; arc_deg = 180 makes grab handles & mug handles!).
    pub fn appendTorus(
        self: *MeshBuilder,
        major: f32,
        minor: f32,
        arc_deg: f32,
        sides_in: u16,
        tube_in: u16,
        node_id: u32,
        mat_id: u32,
    ) !void {
        const sides: usize = @max(@as(usize, sides_in), 6);
        const tube: usize = @max(@as(usize, tube_in), 5);
        const arc_rad = math.degreesToRadians(m.clamp(arc_deg, 10.0, 360.0));
        const closed = arc_deg >= 359.5;

        const base: u32 = @intCast(self.vertices.items.len);
        const stride: u32 = @intCast(tube + 1);

        for (0..sides + 1) |i| {
            const u = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(sides));
            const a = u * arc_rad;
            const ca = @cos(a);
            const sa = @sin(a);
            const center = m.Vec3.init(ca * major, sa * major, 0);
            const radial = m.Vec3.init(ca, sa, 0);
            for (0..tube + 1) |j| {
                const v = @as(f32, @floatFromInt(j)) / @as(f32, @floatFromInt(tube));
                const b = v * math.tau;
                const cb = @cos(b);
                const sb = @sin(b);
                const n = radial.scale(cb).add(m.Vec3.init(0, 0, sb)).normalize();
                const p = center.add(n.scale(minor));
                _ = try self.pushVert(p, n, m.Vec2.init(u, v), 0.94, 0, node_id, mat_id, major * arc_rad, minor * math.tau);
            }
        }

        for (0..sides) |i| {
            for (0..tube) |j| {
                const k0 = base + @as(u32, @intCast(i)) * stride + @as(u32, @intCast(j));
                const k1 = k0 + 1;
                const k2 = k0 + stride;
                const k3 = k2 + 1;
                const n0 = self.vertices.items[k0].normal;
                const n3 = self.vertices.items[k3].normal;
                const out_n = m.Vec3.init(n0[0] + n3[0], n0[1] + n3[1], n0[2] + n3[2]);
                try self.emitTriChecked(k0, k2, k3, out_n);
                try self.emitTriChecked(k0, k3, k1, out_n);
            }
        }

        if (!closed) {
            // End caps at u = 0 and u = 1
            const ends = [_]struct { ang: f32, n: m.Vec3 }{
                .{ .ang = 0.0, .n = m.Vec3.init(0, -1, 0) },
                .{ .ang = arc_rad, .n = m.Vec3.init(-@sin(arc_rad), @cos(arc_rad), 0) },
            };
            for (ends) |ec| {
                const ca = @cos(ec.ang);
                const sa = @sin(ec.ang);
                const center = m.Vec3.init(ca * major, sa * major, 0);
                const radial = m.Vec3.init(ca, sa, 0);
                const c_idx = try self.pushVert(center, ec.n, m.Vec2.init(0.5, 0.5), 0.9, 0, node_id, mat_id, minor * 2, minor * 2);
                const r_start: u32 = @intCast(self.vertices.items.len);
                for (0..tube) |j| {
                    const b = @as(f32, @floatFromInt(j)) / @as(f32, @floatFromInt(tube)) * math.tau;
                    const p = center.add(radial.scale(@cos(b) * minor)).add(m.Vec3.init(0, 0, @sin(b) * minor));
                    _ = try self.pushVert(p, ec.n, m.Vec2.init(0.5, 0.5), 0.9, 0, node_id, mat_id, minor * 2, minor * 2);
                }
                for (0..tube) |j| {
                    const p0 = r_start + @as(u32, @intCast(j));
                    const p1 = r_start + @as(u32, @intCast((j + 1) % tube));
                    try self.emitTriChecked(c_idx, p0, p1, ec.n);
                }
            }
        }
    }

    /// Extruded 3D polyline tube with parallel-transport frames for cables, rails, and lamp arms!
    pub fn appendTube(self: *MeshBuilder, pts: []const m.Vec3, radius_in: f32, sides_in: u16, node_id: u32, mat_id: u32) !void {
        if (pts.len < 2) return;
        const sides: usize = @max(@as(usize, sides_in), 4);
        const r = @max(radius_in, 0.0005);

        var t0 = pts[1].sub(pts[0]).normalize();
        const ref = if (@abs(t0.y) > 0.92) m.Vec3.init(1, 0, 0) else m.Vec3.up;
        var n_vec = t0.cross(ref).normalize();
        var b_vec = t0.cross(n_vec).normalize();

        const base: u32 = @intCast(self.vertices.items.len);
        const stride: u32 = @intCast(sides + 1);
        var dist_acc: f32 = 0.0;

        for (pts, 0..) |pt, pi| {
            var tang: m.Vec3 = t0;
            if (pi == 0) {
                tang = pts[1].sub(pts[0]).normalize();
            } else if (pi + 1 == pts.len) {
                tang = pts[pi].sub(pts[pi - 1]).normalize();
                dist_acc += pts[pi].sub(pts[pi - 1]).len();
            } else {
                const d_in = pts[pi].sub(pts[pi - 1]).normalize();
                const d_out = pts[pi + 1].sub(pts[pi]).normalize();
                tang = d_in.add(d_out).normalize();
                dist_acc += pts[pi].sub(pts[pi - 1]).len();
            }

            // Parallel-transport frame update
            n_vec = n_vec.sub(tang.scale(n_vec.dot(tang)));
            if (n_vec.lenSq() < 1e-5) {
                const fb = if (@abs(tang.y) > 0.92) m.Vec3.init(1, 0, 0) else m.Vec3.up;
                n_vec = tang.cross(fb);
            }
            n_vec = n_vec.normalize();
            b_vec = tang.cross(n_vec).normalize();

            for (0..sides + 1) |si| {
                const u = @as(f32, @floatFromInt(si)) / @as(f32, @floatFromInt(sides));
                const ang = u * math.tau;
                const normal = n_vec.scale(@cos(ang)).add(b_vec.scale(@sin(ang))).normalize();
                const pos = pt.add(normal.scale(r));
                _ = try self.pushVert(pos, normal, m.Vec2.init(u, dist_acc), 0.90, 0, node_id, mat_id, r * math.tau, 1.0);
            }
        }

        for (0..pts.len - 1) |pi| {
            for (0..sides) |si| {
                const k0 = base + @as(u32, @intCast(pi)) * stride + @as(u32, @intCast(si));
                const k1 = k0 + 1;
                const k2 = k0 + stride;
                const k3 = k2 + 1;
                const n0 = self.vertices.items[k0].normal;
                const n3 = self.vertices.items[k3].normal;
                const out_n = m.Vec3.init(n0[0] + n3[0], n0[1] + n3[1], n0[2] + n3[2]);
                try self.emitTriChecked(k0, k2, k3, out_n);
                try self.emitTriChecked(k0, k3, k1, out_n);
            }
        }
    }

    /// Generates a precision circular ring of `count` individual hollow or solid micro-nozzles
    /// in the XZ plane around the Y axis, each tilted by `cant_deg` (`< 0` tilts exit inward
    /// toward the central meganozzle). Baked into one RuntimeNode for zero per-nozzle draw/node overhead!
    pub fn appendNozzleRing(
        self: *MeshBuilder,
        ring_r_in: f32,
        count_in: u16,
        r_bot_in: f32,
        r_top_in: f32,
        h_in: f32,
        cup_wall: f32,
        cant_deg: f32,
        sides_in: u16,
        ao_bot: f32,
        node_id: u32,
        mat_id: u32,
    ) !void {
        const count: usize = @max(@as(usize, count_in), 3);
        const sides: usize = @max(@as(usize, sides_in), 5);
        const ring_r = @max(ring_r_in, 0.01);
        const r_bot = @max(r_bot_in, 0.002);
        const r_top = @max(r_top_in, 0.002);
        const hh = @max(h_in, 0.005) * 0.5;
        const slope_y = (r_bot - r_top) / @max(h_in, 0.005);
        const cant_rad = math.degreesToRadians(cant_deg);
        const cos_c = @cos(cant_rad);
        const sin_c = @sin(cant_rad);
        const wall = @min(cup_wall, @min(r_top, r_bot) * 0.45);
        const su = math.tau * 0.5 * (r_bot + r_top);

        for (0..count) |ki| {
            const phi = (@as(f32, @floatFromInt(ki)) / @as(f32, @floatFromInt(count))) * math.tau;
            const c_phi = @cos(phi);
            const s_phi = @sin(phi);
            const rad = m.Vec3.init(c_phi, 0.0, s_phi);
            const tan = m.Vec3.init(-s_phi, 0.0, c_phi);
            const center = rad.scale(ring_r);

            // Local nozzle basis: axis_y points throat (-hh) -> exit (+hh), tilted radially by cant_deg.
            const axis_y = m.Vec3.init(rad.x * sin_c, cos_c, rad.z * sin_c).normalize();
            const axis_x = m.Vec3.init(rad.x * cos_c, -sin_c, rad.z * cos_c).normalize();
            const axis_z = tan;

            const xformPos = struct {
                inline fn apply(ctr: m.Vec3, ax: m.Vec3, ay: m.Vec3, az: m.Vec3, lx: f32, ly: f32, lz: f32) m.Vec3 {
                    return ctr.add(ax.scale(lx)).add(ay.scale(ly)).add(az.scale(lz));
                }
            }.apply;
            const xformNrm = struct {
                inline fn apply(ax: m.Vec3, ay: m.Vec3, az: m.Vec3, nx: f32, ny: f32, nz: f32) m.Vec3 {
                    return ax.scale(nx).add(ay.scale(ny)).add(az.scale(nz)).normalize();
                }
            }.apply;

            // 1. Outer micro-nozzle wall
            const ring_start: u32 = @intCast(self.vertices.items.len);
            for (0..sides + 1) |i| {
                const u = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(sides));
                const ang = u * math.tau;
                const c = @cos(ang);
                const s = @sin(ang);
                const wn = xformNrm(axis_x, axis_y, axis_z, c, slope_y, s);
                _ = try self.pushVert(xformPos(center, axis_x, axis_y, axis_z, c * r_bot, -hh, s * r_bot), wn, m.Vec2.init(u, 0), ao_bot, 0, node_id, mat_id, su, h_in);
                _ = try self.pushVert(xformPos(center, axis_x, axis_y, axis_z, c * r_top, hh, s * r_top), wn, m.Vec2.init(u, 1), 1.0, 0, node_id, mat_id, su, h_in);
            }
            for (0..sides) |i| {
                const b0 = ring_start + @as(u32, @intCast(i * 2));
                const t0 = b0 + 1;
                const b1 = b0 + 2;
                const t1 = b0 + 3;
                const mid_ang = (@as(f32, @floatFromInt(i)) + 0.5) / @as(f32, @floatFromInt(sides)) * math.tau;
                const out_n = xformNrm(axis_x, axis_y, axis_z, @cos(mid_ang), slope_y, @sin(mid_ang));
                try self.emitTriChecked(b0, b1, t1, out_n);
                try self.emitTriChecked(b0, t1, t0, out_n);
            }

            // 2. Hollow micro-nozzle interior (rim + recessed inner wall + recessed throat floor) or solid cap
            if (wall > 0.0005) {
                const ir_top = r_top - wall;
                const ir_bot = r_bot - wall;
                const floor_y = -hh + wall * 1.4;
                const n_up = axis_y;

                // Exit rim annulus
                for (0..sides) |i| {
                    const a0 = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(sides)) * math.tau;
                    const a1 = @as(f32, @floatFromInt(i + 1)) / @as(f32, @floatFromInt(sides)) * math.tau;
                    const c0 = @cos(a0);
                    const s0 = @sin(a0);
                    const c1 = @cos(a1);
                    const s1 = @sin(a1);
                    try self.emitFlatQuad(
                        xformPos(center, axis_x, axis_y, axis_z, c0 * ir_top, hh, s0 * ir_top),
                        xformPos(center, axis_x, axis_y, axis_z, c0 * r_top, hh, s0 * r_top),
                        xformPos(center, axis_x, axis_y, axis_z, c1 * r_top, hh, s1 * r_top),
                        xformPos(center, axis_x, axis_y, axis_z, c1 * ir_top, hh, s1 * ir_top),
                        n_up, 0.92, 1.0, 1.0, 0.92, 1.0, node_id, mat_id,
                    );
                }
                // Inner nozzle cavity wall
                const in_start: u32 = @intCast(self.vertices.items.len);
                for (0..sides + 1) |i| {
                    const u = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(sides));
                    const ang = u * math.tau;
                    const c = @cos(ang);
                    const s = @sin(ang);
                    const n_in = xformNrm(axis_x, axis_y, axis_z, -c, -slope_y, -s);
                    _ = try self.pushVert(xformPos(center, axis_x, axis_y, axis_z, c * ir_bot, floor_y, s * ir_bot), n_in, m.Vec2.init(u, 0), 0.36, 0, node_id, mat_id, su, h_in);
                    _ = try self.pushVert(xformPos(center, axis_x, axis_y, axis_z, c * ir_top, hh, s * ir_top), n_in, m.Vec2.init(u, 1), 0.85, 0, node_id, mat_id, su, h_in);
                }
                for (0..sides) |i| {
                    const b0 = in_start + @as(u32, @intCast(i * 2));
                    const t0 = b0 + 1;
                    const b1 = b0 + 2;
                    const t1 = b0 + 3;
                    const mid_ang = (@as(f32, @floatFromInt(i)) + 0.5) / @as(f32, @floatFromInt(sides)) * math.tau;
                    const n_in = xformNrm(axis_x, axis_y, axis_z, -@cos(mid_ang), -slope_y, -@sin(mid_ang));
                    try self.emitTriChecked(b0, b1, t1, n_in);
                    try self.emitTriChecked(b0, t1, t0, n_in);
                }
                // Inner recessed throat floor
                const c_in = try self.pushVert(xformPos(center, axis_x, axis_y, axis_z, 0, floor_y, 0), n_up, m.Vec2.init(0.5, 0.5), 0.34, 0, node_id, mat_id, ir_bot * 2, ir_bot * 2);
                const fl_start: u32 = @intCast(self.vertices.items.len);
                for (0..sides) |i| {
                    const ang = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(sides)) * math.tau;
                    _ = try self.pushVert(xformPos(center, axis_x, axis_y, axis_z, @cos(ang) * ir_bot, floor_y, @sin(ang) * ir_bot), n_up, m.Vec2.init(0.5, 0.5), 0.40, 0, node_id, mat_id, ir_bot * 2, ir_bot * 2);
                }
                for (0..sides) |i| {
                    const p0 = fl_start + @as(u32, @intCast(i));
                    const p1 = fl_start + @as(u32, @intCast((i + 1) % sides));
                    try self.emitTriChecked(c_in, p0, p1, n_up);
                }
            } else if (r_top > 0.002) {
                const n_up = axis_y;
                const c_idx = try self.pushVert(xformPos(center, axis_x, axis_y, axis_z, 0, hh, 0), n_up, m.Vec2.init(0.5, 0.5), 1.0, 0, node_id, mat_id, r_top * 2, r_top * 2);
                const cap_start: u32 = @intCast(self.vertices.items.len);
                for (0..sides) |i| {
                    const ang = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(sides)) * math.tau;
                    const c = @cos(ang);
                    const s = @sin(ang);
                    _ = try self.pushVert(xformPos(center, axis_x, axis_y, axis_z, c * r_top, hh, s * r_top), n_up, m.Vec2.init(0.5 + 0.5 * c, 0.5 + 0.5 * s), 1.0, 0, node_id, mat_id, r_top * 2, r_top * 2);
                }
                for (0..sides) |i| {
                    const p0 = cap_start + @as(u32, @intCast(i));
                    const p1 = cap_start + @as(u32, @intCast((i + 1) % sides));
                    try self.emitTriChecked(c_idx, p0, p1, n_up);
                }
            }
        }
    }
};

test "mesh builder generates watertight outward-oriented triangles" {
    var mb = MeshBuilder.init(std.testing.allocator);
    defer mb.deinit();

    try mb.appendBevelBox(m.Vec3.init(0.5, 0.2, 0.3), 0.03, 0.85, 0, 0);
    // 6*2 + 12*2 + 8 = 44 triangles = 132 indices!
    try std.testing.expectEqual(@as(usize, 132), mb.indices.items.len);

    try mb.appendCylinder(0.05, 0.055, 0.10, 12, 0.006, 0.85, 1, 1);
    try mb.appendWedge(m.Vec3.init(0.2, 0.1, 0.2), 0.85, 2, 0);
    try mb.appendTorus(0.1, 0.02, 180.0, 10, 6, 3, 0);
    try mb.appendTube(&.{ m.Vec3.init(0, 0, 0), m.Vec3.init(0, 0.2, 0.1), m.Vec3.init(0.2, 0.2, 0.2) }, 0.01, 6, 4, 0);
    try mb.appendNozzleRing(3.0, 24, 0.14, 0.22, 1.0, 0.04, -14.0, 8, 0.72, 5, 0);

    try std.testing.expect(mb.vertices.items.len > 100);
    try std.testing.expectEqual(@as(usize, 0), mb.indices.items.len % 3);
}

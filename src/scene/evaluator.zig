const std = @import("std");
const Allocator = std.mem.Allocator;
const m = @import("../math.zig");
const CameraBasis = @import("../camera.zig").CameraBasis;
const FontAtlas = @import("../ui/font.zig").FontAtlas;
const expr = @import("expr.zig");
const model = @import("model.zig");
const mesh_gen = @import("mesh_gen.zig");
const state_mod = @import("state.zig");

/// 64-byte per-node world affine matrix in SSBO binding = 0.
pub const NodeGpu = extern struct {
    col0: m.Vec4 = m.Vec4.init(1, 0, 0, 0),
    col1: m.Vec4 = m.Vec4.init(0, 1, 0, 0),
    col2: m.Vec4 = m.Vec4.init(0, 0, 1, 0),
    col3: m.Vec4 = m.Vec4.init(0, 0, 0, 1),

    comptime {
        std.debug.assert(@sizeOf(NodeGpu) == 64);
    }

    pub fn fromMat4(mat: m.Mat4) NodeGpu {
        return .{
            .col0 = mat.cols[0],
            .col1 = mat.cols[1],
            .col2 = mat.cols[2],
            .col3 = mat.cols[3],
        };
    }
};

/// 64-byte per-material GPU block in SSBO binding = 1.
pub const MatGpu = extern struct {
    albedo_rough: m.Vec4 = m.Vec4.init(0.75, 0.75, 0.78, 0.45),
    emissive_metal: m.Vec4 = m.Vec4.init(0, 0, 0, 0),
    pattern: m.Vec4 = m.Vec4.init(0, 1.0, 0.18, 0),
    /// x=transmission, y=ior, z=clearcoat, w=clearcoat_roughness
    optic: m.Vec4 = m.Vec4.init(0, 1.45, 0, 0.08),

    comptime {
        std.debug.assert(@sizeOf(MatGpu) == 64);
    }
};

/// 96-byte world-space quad instance (contact shadows, CRT/LCD screens, 3D SDF text, lamp halos).
pub const WorldQuad = extern struct {
    center_kind: m.Vec4, // xyz = world center, w = kind (0=shadow, 1=screen_bg, 2=world_glyph, 3=additive_glow)
    axis_u: m.Vec4, // xyz = world half-width vector, w = submode
    axis_v: m.Vec4, // xyz = world half-height vector, w = theme_or_corner
    color: m.Vec4, // rgba
    uv: m.Vec4, // u0, v0, u1, v1
    params: m.Vec4, // x = aspect, y = scanline_strength, z = phase_seed, w = extra

    comptime {
        std.debug.assert(@sizeOf(WorldQuad) == 96);
    }
};

pub const MAX_POINT_LIGHTS: usize = 12;
pub const MAX_SPOT_LIGHTS: usize = 2;

pub const PointLightGpu = extern struct {
    pos_inv_r: m.Vec4 = m.Vec4{}, // xyz = world pos, w = 1.0 / radius
    color: m.Vec4 = m.Vec4{}, // rgb = hdr color * intensity, w = enabled (1 or 0)
};

pub const SpotLightGpu = extern struct {
    pos_inv_r: m.Vec4 = m.Vec4{}, // xyz = world pos, w = 1.0 / range
    dir_cos_outer: m.Vec4 = m.Vec4{}, // xyz = unit forward dir, w = cos(outer_half_angle)
    color_cos_inner: m.Vec4 = m.Vec4{}, // rgb = hdr color * intensity, w = cos(inner_half_angle)
};

pub const RuntimeNode = struct {
    parent_idx: ?u32,
    node: *const model.SceneNode,
    rep_pos: m.Vec3,
    rep_rot: m.Vec3,
    mat_id: u32,
    idx_start: u32 = 0,
    idx_count: u32 = 0,
    local_min: m.Vec3 = m.Vec3.zero,
    local_max: m.Vec3 = m.Vec3.zero,
};

pub const CompiledWorkspace = struct {
    gpa: Allocator,
    vertices: []mesh_gen.Vertex,
    indices: []u32,
    runtime_nodes: []RuntimeNode,
    screen_nodes: []u32,
    shadow_nodes: []u32,
    glow_nodes: []u32,

    pub fn deinit(self: *CompiledWorkspace) void {
        self.gpa.free(self.vertices);
        self.gpa.free(self.indices);
        self.gpa.free(self.runtime_nodes);
        self.gpa.free(self.screen_nodes);
        self.gpa.free(self.shadow_nodes);
        self.gpa.free(self.glow_nodes);
    }

    pub fn triangleCount(self: *const CompiledWorkspace) usize {
        return self.indices.len / 3;
    }
};

const BuilderCtx = struct {
    gpa: Allocator,
    scene: *const model.Scene,
    mb: mesh_gen.MeshBuilder,
    rnodes: std.ArrayList(RuntimeNode) = .empty,
    screens: std.ArrayList(u32) = .empty,
    shadows: std.ArrayList(u32) = .empty,
    glows: std.ArrayList(u32) = .empty,

    fn expandNode(
        self: *BuilderCtx,
        nd: *const model.SceneNode,
        parent_idx: ?u32,
        inherited_mat: u32,
        prefab_depth: u8,
    ) !void {
        const rep = nd.repeat orelse model.RepeatSpec{ .count = 1 };
        const count = @max(rep.count, 1);
        const mat_id = nd.material orelse inherited_mat;

        for (0..count) |ri| {
            const rf: f32 = @floatFromInt(ri);
            const r_pos = rep.step.scale(rf);
            const r_rot = rep.rot_step.scale(rf);

            const my_idx: u32 = @intCast(self.rnodes.items.len);
            const idx_start: u32 = @intCast(self.mb.indices.items.len);
            const vert_start: usize = self.mb.vertices.items.len;
            try self.rnodes.append(self.gpa, .{
                .parent_idx = parent_idx,
                .node = nd,
                .rep_pos = r_pos,
                .rep_rot = r_rot,
                .mat_id = mat_id,
            });

            if (nd.shape != .none) {
                try self.mb.appendShape(nd.shape, my_idx, mat_id);
                const idx_end: u32 = @intCast(self.mb.indices.items.len);
                if (idx_end > idx_start and self.mb.vertices.items.len > vert_start) {
                    var bmin = m.Vec3.init(1e9, 1e9, 1e9);
                    var bmax = m.Vec3.init(-1e9, -1e9, -1e9);
                    for (self.mb.vertices.items[vert_start..]) |v| {
                        bmin.x = @min(bmin.x, v.pos[0]);
                        bmin.y = @min(bmin.y, v.pos[1]);
                        bmin.z = @min(bmin.z, v.pos[2]);
                        bmax.x = @max(bmax.x, v.pos[0]);
                        bmax.y = @max(bmax.y, v.pos[1]);
                        bmax.z = @max(bmax.z, v.pos[2]);
                    }
                    self.rnodes.items[my_idx].idx_start = idx_start;
                    self.rnodes.items[my_idx].idx_count = idx_end - idx_start;
                    self.rnodes.items[my_idx].local_min = bmin;
                    self.rnodes.items[my_idx].local_max = bmax;
                }
            }
            if (nd.screen != null) {
                try self.screens.append(self.gpa, my_idx);
            }
            if (nd.contact_shadow != null) {
                try self.shadows.append(self.gpa, my_idx);
            }
            if (nd.glow != null) {
                try self.glows.append(self.gpa, my_idx);
            }

            if (nd.use_prefab) |pf_name| {
                if (prefab_depth < 6) {
                    if (self.scene.findPrefab(pf_name)) |pf_node| {
                        // Inherit caller's material if caller explicitly specified one, otherwise prefab's
                        const pf_inherited = nd.material orelse pf_node.material orelse inherited_mat;
                        try self.expandPrefabRoot(pf_node, my_idx, pf_inherited, nd.material != null, prefab_depth + 1);
                    }
                }
            }

            for (nd.children) |*ch| {
                try self.expandNode(ch, my_idx, mat_id, prefab_depth);
            }
        }
    }

    fn expandPrefabRoot(
        self: *BuilderCtx,
        pf: *const model.SceneNode,
        parent_idx: u32,
        inherited_mat: u32,
        caller_forced_mat: bool,
        depth: u8,
    ) anyerror!void {
        const rep = pf.repeat orelse model.RepeatSpec{ .count = 1 };
        const count = @max(rep.count, 1);
        const mat_id = if (caller_forced_mat) inherited_mat else (pf.material orelse inherited_mat);

        for (0..count) |ri| {
            const rf: f32 = @floatFromInt(ri);
            const my_idx: u32 = @intCast(self.rnodes.items.len);
            const idx_start: u32 = @intCast(self.mb.indices.items.len);
            const vert_start: usize = self.mb.vertices.items.len;
            try self.rnodes.append(self.gpa, .{
                .parent_idx = parent_idx,
                .node = pf,
                .rep_pos = rep.step.scale(rf),
                .rep_rot = rep.rot_step.scale(rf),
                .mat_id = mat_id,
            });

            if (pf.shape != .none) {
                try self.mb.appendShape(pf.shape, my_idx, mat_id);
                const idx_end: u32 = @intCast(self.mb.indices.items.len);
                if (idx_end > idx_start and self.mb.vertices.items.len > vert_start) {
                    var bmin = m.Vec3.init(1e9, 1e9, 1e9);
                    var bmax = m.Vec3.init(-1e9, -1e9, -1e9);
                    for (self.mb.vertices.items[vert_start..]) |v| {
                        bmin.x = @min(bmin.x, v.pos[0]);
                        bmin.y = @min(bmin.y, v.pos[1]);
                        bmin.z = @min(bmin.z, v.pos[2]);
                        bmax.x = @max(bmax.x, v.pos[0]);
                        bmax.y = @max(bmax.y, v.pos[1]);
                        bmax.z = @max(bmax.z, v.pos[2]);
                    }
                    self.rnodes.items[my_idx].idx_start = idx_start;
                    self.rnodes.items[my_idx].idx_count = idx_end - idx_start;
                    self.rnodes.items[my_idx].local_min = bmin;
                    self.rnodes.items[my_idx].local_max = bmax;
                }
            }
            if (pf.screen != null) try self.screens.append(self.gpa, my_idx);
            if (pf.contact_shadow != null) try self.shadows.append(self.gpa, my_idx);
            if (pf.glow != null) try self.glows.append(self.gpa, my_idx);

            for (pf.children) |*ch| {
                try self.expandNode(ch, my_idx, mat_id, depth);
            }
        }
    }
};

pub fn compileWorkspace(gpa: Allocator, scene: *const model.Scene) !CompiledWorkspace {
    var ctx = BuilderCtx{
        .gpa = gpa,
        .scene = scene,
        .mb = mesh_gen.MeshBuilder.init(gpa),
    };
    errdefer {
        ctx.mb.deinit();
        ctx.rnodes.deinit(gpa);
        ctx.screens.deinit(gpa);
        ctx.shadows.deinit(gpa);
        ctx.glows.deinit(gpa);
    }

    for (scene.nodes) |*nd| {
        try ctx.expandNode(nd, null, 0, 0);
    }

    // Ensure at least 1 dummy triangle if scene has 0 shapes so GPU buffers are always valid
    if (ctx.mb.vertices.items.len == 0) {
        if (ctx.rnodes.items.len == 0) {
            const dummy = &scene.nodes;
            _ = dummy;
        }
        try ctx.mb.appendBox(m.Vec3.init(0.001, 0.001, 0.001), 1.0, 0, 0);
    }

    return .{
        .gpa = gpa,
        .vertices = try ctx.mb.vertices.toOwnedSlice(gpa),
        .indices = try ctx.mb.indices.toOwnedSlice(gpa),
        .runtime_nodes = try ctx.rnodes.toOwnedSlice(gpa),
        .screen_nodes = try ctx.screens.toOwnedSlice(gpa),
        .shadow_nodes = try ctx.shadows.toOwnedSlice(gpa),
        .glow_nodes = try ctx.glows.toOwnedSlice(gpa),
    };
}

pub const FrameState = struct {
    gpa: Allocator,
    world_mats: std.ArrayList(m.Mat4) = .empty,
    node_gpus: std.ArrayList(NodeGpu) = .empty,
    mat_gpus: std.ArrayList(MatGpu) = .empty,
    world_quads: std.ArrayList(WorldQuad) = .empty,
    var_entries: std.ArrayList(expr.Expr.VarEntry) = .empty,
    lights: [MAX_POINT_LIGHTS]PointLightGpu = @splat(.{}),
    spot_lights: [MAX_SPOT_LIGHTS]SpotLightGpu = @splat(.{}),
    sun_dir: m.Vec3 = m.Vec3.init(-0.4, 0.5, -0.76),
    sun_intensity: f32 = 0.85,
    ambient: f32 = 0.42,
    mirror: ?model.MirrorDef = null,

    pub fn init(gpa: Allocator) FrameState {
        return .{ .gpa = gpa };
    }

    pub fn deinit(self: *FrameState) void {
        self.world_mats.deinit(self.gpa);
        self.node_gpus.deinit(self.gpa);
        self.mat_gpus.deinit(self.gpa);
        self.world_quads.deinit(self.gpa);
        self.var_entries.deinit(self.gpa);
    }

    pub fn evaluate(
        self: *FrameState,
        scene: *const model.Scene,
        comp: *const CompiledWorkspace,
        atlas_opt: ?*const FontAtlas,
        cam: CameraBasis,
        t_raw: f32,
    ) !void {
        return self.evaluateWithState(scene, comp, atlas_opt, cam, t_raw, null);
    }

    pub fn evaluateWithState(
        self: *FrameState,
        scene: *const model.Scene,
        comp: *const CompiledWorkspace,
        atlas_opt: ?*const FontAtlas,
        cam: CameraBasis,
        t_raw: f32,
        state_opt: ?*const state_mod.StateStore,
    ) !void {
        const t = if (scene.loop and scene.duration > 0.05) @mod(t_raw, scene.duration) else t_raw;
        self.mirror = scene.mirror;

        self.var_entries.clearRetainingCapacity();
        for (scene.vars) |vd| {
            const val = if (state_opt) |st|
                (st.lookupVarOrPull(vd.name) orelse vd.val.eval(t, self.var_entries.items))
            else
                vd.val.eval(t, self.var_entries.items);
            try self.var_entries.append(self.gpa, .{ .name = vd.name, .val = val });
        }
        if (state_opt) |st| {
            for (st.entries.items) |se| {
                var exists = false;
                for (self.var_entries.items) |ve| {
                    if (std.mem.eql(u8, ve.name, se.name)) {
                        exists = true;
                        break;
                    }
                }
                if (!exists) {
                    try self.var_entries.append(self.gpa, .{ .name = se.name, .val = se.smooth });
                }
            }
        }
        const vars = self.var_entries.items;

        // Environment dynamic parameters
        self.sun_dir = scene.environment.sun_dir.eval(t, vars).normalize();
        self.sun_intensity = scene.environment.sun_intensity.eval(t, vars);
        self.ambient = scene.environment.ambient.eval(t, vars);

        // Point lights (if > MAX_POINT_LIGHTS, e.g. 9 streamed city tiles, select the strongest local 12 around cam.pos)
        self.lights = @splat(.{});
        self.spot_lights = @splat(.{});
        if (scene.lights.len <= MAX_POINT_LIGHTS) {
            for (0..scene.lights.len) |li| {
                const lt = &scene.lights[li];
                const lpos = lt.pos.eval(t, vars);
                const lcol = lt.color.eval(t, vars);
                const lint = lt.intensity.eval(t, vars);
                const inv_r = 1.0 / @max(lt.radius, 0.15);
                self.lights[li] = .{
                    .pos_inv_r = m.Vec4.fromVec3(lpos, inv_r),
                    .color = m.Vec4.fromVec3(lcol.scale(lint), 1.0),
                };
            }
        } else {
            var best_scores: [MAX_POINT_LIGHTS]f32 = @splat(-1.0);
            var filled: usize = 0;
            for (scene.lights) |*lt| {
                const lpos = lt.pos.eval(t, vars);
                const lint = lt.intensity.eval(t, vars);
                if (lint <= 0.001) continue;
                const lcol = lt.color.eval(t, vars);
                const inv_r = 1.0 / @max(lt.radius, 0.15);
                const d2 = lpos.sub(cam.pos).lenSq();
                const score = lint / (1.0 + d2 * inv_r * inv_r * 0.5);
                const gpu_lt = PointLightGpu{
                    .pos_inv_r = m.Vec4.fromVec3(lpos, inv_r),
                    .color = m.Vec4.fromVec3(lcol.scale(lint), 1.0),
                };
                if (filled < MAX_POINT_LIGHTS) {
                    self.lights[filled] = gpu_lt;
                    best_scores[filled] = score;
                    filled += 1;
                } else {
                    var min_idx: usize = 0;
                    for (1..MAX_POINT_LIGHTS) |k| {
                        if (best_scores[k] < best_scores[min_idx]) min_idx = k;
                    }
                    if (score > best_scores[min_idx]) {
                        self.lights[min_idx] = gpu_lt;
                        best_scores[min_idx] = score;
                    }
                }
            }
        }

        // Materials
        try self.mat_gpus.resize(self.gpa, @max(scene.materials.len, 1));
        if (scene.materials.len == 0) {
            self.mat_gpus.items[0] = .{};
        } else {
            for (scene.materials, 0..) |*mat, mi| {
                const alb = mat.albedo.eval(t, vars);
                const rgh = m.clamp(mat.roughness.eval(t, vars), 0.04, 1.0);
                const met = m.clamp(mat.metallic.eval(t, vars), 0.0, 1.0);
                const emi = mat.emission.eval(t, vars);
                self.mat_gpus.items[mi] = .{
                    .albedo_rough = m.Vec4.fromVec3(alb, rgh),
                    .emissive_metal = m.Vec4.fromVec3(emi, met),
                    .pattern = m.Vec4.init(@floatFromInt(@intFromEnum(mat.pattern)), mat.pattern_scale, mat.pattern_strength, mat.sheen),
                    .optic = m.Vec4.init(
                        m.clamp(mat.transmission, 0.0, 1.0),
                        m.clamp(mat.ior, 1.0, 2.5),
                        m.clamp(mat.clearcoat, 0.0, 1.0),
                        m.clamp(mat.clearcoat_roughness, 0.02, 0.6),
                    ),
                };
            }
        }

        // Hierarchical node transforms
        const n_nodes = comp.runtime_nodes.len;
        try self.world_mats.resize(self.gpa, @max(n_nodes, 1));
        try self.node_gpus.resize(self.gpa, @max(n_nodes, 1));
        if (n_nodes == 0) {
            self.world_mats.items[0] = m.Mat4.identity;
            self.node_gpus.items[0] = NodeGpu.fromMat4(m.Mat4.identity);
        } else {
            for (comp.runtime_nodes, 0..) |rn, ni| {
                const pos = rn.node.pos.eval(t, vars).add(rn.rep_pos);
                const rot = rn.node.rot.eval(t, vars).add(rn.rep_rot);
                const scl = rn.node.scale.eval(t, vars);
                const local = m.Mat4.fromTRS(pos, rot, scl);
                const world = if (rn.parent_idx) |pidx| self.world_mats.items[pidx].mul(local) else local;
                self.world_mats.items[ni] = world;
                self.node_gpus.items[ni] = NodeGpu.fromMat4(world);
            }
        }

        // World-space quads: 1) Contact shadows, 2) 3D Screens + World SDF Text, 3) Lamp/LED glows
        self.world_quads.clearRetainingCapacity();

        for (comp.shadow_nodes) |nidx| {
            const sh = comp.runtime_nodes[nidx].node.contact_shadow.?;
            const wm = self.world_mats.items[nidx];
            const center = wm.transformPoint(sh.offset);
            const right = wm.transformDir(m.Vec3.init(sh.size.x, 0, 0));
            const fwd = wm.transformDir(m.Vec3.init(0, 0, sh.size.y));
            try self.world_quads.append(self.gpa, .{
                .center_kind = m.Vec4.fromVec3(center, 0.0),
                .axis_u = m.Vec4.fromVec3(right, 0.0),
                .axis_v = m.Vec4.fromVec3(fwd, sh.corner_ratio),
                .color = m.Vec4.init(0.01, 0.01, 0.015, sh.opacity),
                .uv = m.Vec4.init(0, 0, 1, 1),
                .params = m.Vec4.init(sh.size.x / @max(sh.size.y, 0.001), 0, 0, 0),
            });
        }

        for (comp.screen_nodes, 0..) |nidx, s_ord| {
            var sc = comp.runtime_nodes[nidx].node.screen.?;
            if (state_opt) |st| {
                for (sc.states) |sst| {
                    if (st.isSatisfied(sst.when)) {
                        if (sst.theme) |th| sc.theme = th;
                        if (sst.title) |ttl| sc.title = ttl;
                        if (sst.lines) |lns| sc.lines = lns;
                    }
                }
            }
            const wm = self.world_mats.items[nidx];
            try self.emitScreenQuads(wm, &sc, atlas_opt, @floatFromInt(s_ord));
        }

        for (comp.glow_nodes) |nidx| {
            const gl = comp.runtime_nodes[nidx].node.glow.?;
            const wm = self.world_mats.items[nidx];
            const center = wm.transformPoint(gl.offset);
            const col = gl.color.eval(t, vars);
            const inten = gl.intensity.eval(t, vars);
            if (inten > 0.002) {
                try self.world_quads.append(self.gpa, .{
                    .center_kind = m.Vec4.fromVec3(center, 3.0),
                    .axis_u = m.Vec4.fromVec3(cam.right.scale(gl.radius), 0),
                    .axis_v = m.Vec4.fromVec3(cam.up.scale(gl.radius), 0),
                    .color = m.Vec4.fromVec3(col.scale(inten), 0.0), // premultiplied alpha=0 -> additive!
                    .uv = m.Vec4.init(0, 0, 1, 1),
                    .params = m.Vec4.init(1.0, 0, 0, 0),
                });
            }
        }
    }

    fn themeColors(theme: model.ScreenTheme) struct { bg: m.Vec4, fg: m.Vec3, dim: m.Vec3 } {
        return switch (theme) {
            .amber => .{
                .bg = m.Vec4.init(0.035, 0.020, 0.008, 0.98),
                .fg = m.Vec3.init(1.65, 0.92, 0.22),
                .dim = m.Vec3.init(1.10, 0.58, 0.14),
            },
            .green => .{
                .bg = m.Vec4.init(0.010, 0.032, 0.016, 0.98),
                .fg = m.Vec3.init(0.32, 1.55, 0.62),
                .dim = m.Vec3.init(0.20, 0.98, 0.40),
            },
            .cyan => .{
                .bg = m.Vec4.init(0.012, 0.026, 0.042, 0.98),
                .fg = m.Vec3.init(0.42, 1.38, 1.70),
                .dim = m.Vec3.init(0.28, 0.88, 1.15),
            },
            .paper => .{
                .bg = m.Vec4.init(0.82, 0.78, 0.69, 0.99),
                .fg = m.Vec3.init(0.11, 0.12, 0.15),
                .dim = m.Vec3.init(0.26, 0.28, 0.32),
            },
            .bot => .{
                .bg = m.Vec4.init(0.015, 0.022, 0.030, 0.99),
                .fg = m.Vec3.init(0.45, 1.65, 1.35),
                .dim = m.Vec3.init(1.50, 0.92, 0.28),
            },
            .nixie => .{
                .bg = m.Vec4.init(0.028, 0.012, 0.008, 0.98),
                .fg = m.Vec3.init(2.10, 0.72, 0.18),
                .dim = m.Vec3.init(1.25, 0.42, 0.12),
            },
            .plaque => .{
                .bg = m.Vec4.init(0.12, 0.13, 0.15, 0.98),
                .fg = m.Vec3.init(0.92, 0.86, 0.72),
                .dim = m.Vec3.init(0.75, 0.52, 0.22),
            },
        };
    }

    fn emitScreenQuads(
        self: *FrameState,
        wm: m.Mat4,
        sc: *const model.ScreenSpec,
        atlas_opt: ?*const FontAtlas,
        seed: f32,
    ) !void {
        const hw = @max(sc.size.x * 0.5, 0.005);
        const hh = @max(sc.size.y * 0.5, 0.005);
        const pal = themeColors(sc.theme);

        const bg_center = wm.transformPoint(m.Vec3.init(0, 0, 0.0008));
        const right_unit = wm.transformDir(m.Vec3.init(1, 0, 0)).normalize();
        const up_unit = wm.transformDir(m.Vec3.init(0, 1, 0)).normalize();
        const fwd_unit = wm.transformDir(m.Vec3.init(0, 0, 1)).normalize();

        const scan: f32 = if (sc.theme == .paper or sc.theme == .plaque) 0.0 else 1.0;

        // 1. Screen backing + procedural shader display
        try self.world_quads.append(self.gpa, .{
            .center_kind = m.Vec4.fromVec3(bg_center, 1.0),
            .axis_u = m.Vec4.fromVec3(right_unit.scale(hw), @floatFromInt(@intFromEnum(sc.mode))),
            .axis_v = m.Vec4.fromVec3(up_unit.scale(hh), @floatFromInt(@intFromEnum(sc.theme))),
            .color = pal.bg,
            .uv = m.Vec4.fromVec3(pal.fg, 1.0),
            .params = m.Vec4.init(sc.size.x / @max(sc.size.y, 0.001), scan, seed, 0),
        });

        // 2. Crisp 3D SDF text glyphs on the screen face
        const atlas = atlas_opt orelse return;
        if (sc.title.len == 0 and sc.lines.len == 0) return;

        const base_ratio: f32 = switch (sc.mode) {
            .clock, .label => 0.36,
            .bot_face => 0.16,
            else => 0.074,
        };
        const font_h = m.clamp(sc.size.y * base_ratio * sc.font_scale, 0.004, sc.size.y * 0.62);
        const m_per_px = font_h / @max(atlas.raw.pixel_height, 1.0);
        const line_step = atlas.raw.line_height * m_per_px * 1.08;

        const pad_x = sc.size.x * 0.055;
        const pad_y = sc.size.y * 0.075;
        const left_x = -hw + pad_x;
        var cur_top_y = hh - pad_y;
        const z_lift = fwd_unit.scale(0.0024);

        if (sc.title.len > 0) {
            const title_x = if (sc.mode == .label or sc.mode == .clock) blk: {
                const tw = atlas.measureWidth(sc.title, atlas.raw.pixel_height) * m_per_px;
                break :blk -tw * 0.5;
            } else left_x;
            if (sc.mode == .label and sc.lines.len == 0) {
                const cap_h = (atlas.raw.ascender - atlas.raw.descender) * m_per_px;
                cur_top_y = cap_h * 0.5;
            }
            try self.emitWorldLine(bg_center.add(z_lift), right_unit, up_unit, atlas, title_x, cur_top_y, m_per_px, hw - pad_x * 0.35, sc.title, pal.fg);
            cur_top_y -= line_step * 1.22;
        }

        for (sc.lines) |line| {
            if (cur_top_y - font_h < -hh + pad_y * 0.35) break;
            const lscale = if (sc.mode == .clock or sc.mode == .label) m_per_px * 0.88 else m_per_px;
            const lx = if (sc.mode == .clock or sc.mode == .label) blk: {
                const lw = atlas.measureWidth(line, atlas.raw.pixel_height) * lscale;
                break :blk -lw * 0.5;
            } else left_x;
            try self.emitWorldLine(bg_center.add(z_lift), right_unit, up_unit, atlas, lx, cur_top_y, lscale, hw - pad_x * 0.35, line, pal.dim);
            cur_top_y -= line_step;
        }
    }

    fn emitWorldLine(
        self: *FrameState,
        plane_origin: m.Vec3,
        right_u: m.Vec3,
        up_u: m.Vec3,
        atlas: *const FontAtlas,
        start_x: f32,
        top_y: f32,
        m_per_px: f32,
        max_x: f32,
        str: []const u8,
        col: m.Vec3,
    ) !void {
        const baseline_y = top_y - atlas.raw.ascender * m_per_px;
        var pen_x = start_x;

        var it = std.unicode.Utf8View.initUnchecked(str).iterator();
        while (it.nextCodepoint()) |cp| {
            if (atlas.getGlyph(cp)) |g| {
                const adv = g.advance * m_per_px;
                if (pen_x + adv > max_x + 0.004) break;
                if (g.width > 0 and g.height > 0) {
                    const gw = g.width * m_per_px;
                    const gh = g.height * m_per_px;
                    const gx0 = pen_x + g.bearing_x * m_per_px;
                    const gy_top = baseline_y + g.bearing_y * m_per_px;
                    const cx = gx0 + gw * 0.5;
                    const cy = gy_top - gh * 0.5;
                    const wpos = plane_origin.add(right_u.scale(cx)).add(up_u.scale(cy));

                    try self.world_quads.append(self.gpa, .{
                        .center_kind = m.Vec4.fromVec3(wpos, 2.0),
                        .axis_u = m.Vec4.fromVec3(right_u.scale(gw * 0.5), 0),
                        .axis_v = m.Vec4.fromVec3(up_u.scale(gh * 0.5), 0),
                        .color = m.Vec4.fromVec3(col, 1.0),
                        // Flip V (v1 at bottom -axis_v, v0 at top +axis_v) so glyphs read upright in +Y-up 3D!
                        .uv = m.Vec4.init(g.u0, g.v1, g.u1, g.v0),
                        .params = m.Vec4.init(1.0, 0, 0, 0),
                    });
                }
                pen_x += adv;
            } else {
                pen_x += atlas.raw.pixel_height * 0.5 * m_per_px;
            }
        }
    }
};

pub const SceneRayHit = struct {
    pos: m.Vec3,
    normal: m.Vec3,
    distance: f32,
    node_idx: u32,
};

fn rayAabbHits(ro: m.Vec3, rd: m.Vec3, bmin: m.Vec3, bmax: m.Vec3, max_t: f32) bool {
    var tmin: f32 = 0.0;
    var tmax: f32 = max_t;
    inline for (.{ "x", "y", "z" }) |axis| {
        const o = @field(ro, axis);
        const d = @field(rd, axis);
        const mn = @field(bmin, axis);
        const mx = @field(bmax, axis);
        if (@abs(d) < 1e-6) {
            if (o < mn or o > mx) return false;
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
            if (tmin > tmax) return false;
        }
    }
    return tmax >= 0.04 and tmin <= max_t;
}

/// Exact Möller–Trumbore raycast against all visible geometry in the evaluated scene
/// (including stitched add-ons), using per-node world AABB culling for speed.
pub fn raycastScene(
    scene: *const model.Scene,
    comp: *const CompiledWorkspace,
    world_mats: []const m.Mat4,
    ray_origin: m.Vec3,
    ray_dir: m.Vec3,
    max_dist: f32,
) ?SceneRayHit {
    var best: ?SceneRayHit = null;
    var best_t: f32 = max_dist;

    for (comp.runtime_nodes, 0..) |rn, ni| {
        if (rn.idx_count < 3 or ni >= world_mats.len) continue;
        if (rn.mat_id < scene.materials.len and scene.materials[rn.mat_id].transmission > 0.90) continue;

        const wm = world_mats[ni];
        const c0 = wm.cols[0].xyz();
        const c1 = wm.cols[1].xyz();
        const c2 = wm.cols[2].xyz();
        if (c0.lenSq() < 1e-8 or c1.lenSq() < 1e-8 or c2.lenSq() < 1e-8) continue;

        // World AABB from transformed local AABB
        const lcenter = rn.local_min.add(rn.local_max).scale(0.5);
        const lext = rn.local_max.sub(rn.local_min).scale(0.5);
        const wcenter = wm.transformPoint(lcenter);
        const wext = m.Vec3.init(
            @abs(c0.x) * lext.x + @abs(c1.x) * lext.y + @abs(c2.x) * lext.z + 0.004,
            @abs(c0.y) * lext.x + @abs(c1.y) * lext.y + @abs(c2.y) * lext.z + 0.004,
            @abs(c0.z) * lext.x + @abs(c1.z) * lext.y + @abs(c2.z) * lext.z + 0.004,
        );
        if (!rayAabbHits(ray_origin, ray_dir, wcenter.sub(wext), wcenter.add(wext), best_t)) continue;

        const start: usize = @intCast(rn.idx_start);
        const end: usize = @min(start + @as(usize, @intCast(rn.idx_count)), comp.indices.len);
        var ti: usize = start;
        while (ti + 2 < end) : (ti += 3) {
            const idx0 = comp.indices[ti];
            const idx1 = comp.indices[ti + 1];
            const idx2 = comp.indices[ti + 2];
            if (idx0 >= comp.vertices.len or idx1 >= comp.vertices.len or idx2 >= comp.vertices.len) continue;

            const pv0 = comp.vertices[idx0].pos;
            const pv1 = comp.vertices[idx1].pos;
            const pv2 = comp.vertices[idx2].pos;
            const v0 = wm.transformPoint(m.Vec3.init(pv0[0], pv0[1], pv0[2]));
            const v1 = wm.transformPoint(m.Vec3.init(pv1[0], pv1[1], pv1[2]));
            const v2 = wm.transformPoint(m.Vec3.init(pv2[0], pv2[1], pv2[2]));

            const e1 = v1.sub(v0);
            const e2 = v2.sub(v0);
            const h = ray_dir.cross(e2);
            const a = e1.dot(h);
            if (@abs(a) < 1e-7) continue;

            const f = 1.0 / a;
            const s = ray_origin.sub(v0);
            const u = f * s.dot(h);
            if (u < -1e-4 or u > 1.0 + 1e-4) continue;

            const q = s.cross(e1);
            const v = f * ray_dir.dot(q);
            if (v < -1e-4 or u + v > 1.0 + 1e-4) continue;

            const t = f * e2.dot(q);
            if (t >= 0.06 and t < best_t) {
                var n = e1.cross(e2);
                if (n.lenSq() < 1e-10) continue;
                n = n.normalize();
                if (n.dot(ray_dir) > 0.0) n = n.neg();
                best_t = t;
                best = .{
                    .pos = ray_origin.add(ray_dir.scale(t)),
                    .normal = n,
                    .distance = t,
                    .node_idx = @intCast(ni),
                };
            }
        }
    }
    return best;
}

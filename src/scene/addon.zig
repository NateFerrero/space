//! Add-on links: standalone scenes (an elevator car, a deck lobby, ...) that are summoned on demand and
//! *stitched* into the active scene, instead of being entered through a door + scene transition.
//!
//! Lifecycle of a link (see `model.AddonLink`):
//!
//!   idle ── summon ──▶ loading (read → parse → compile → "travel" time floor) ──▶ ready (stitched)
//!                          │                                                          │
//!                          └── file missing ⇒ `offline`, summon is rejected           └── doors open
//!
//! The load stage is spread over frames (one phase per `step`) so the player keeps walking around while
//! the car "arrives". Once the stage completes the linked scene's geometry, materials, lights, controls
//! and computers are merged into a `Composite` that the app renders / interacts with instead of the bare
//! host scene — at exactly the moment the doors start to open. Links declared by a stitched scene nest,
//! with their mount transforms composed.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const m = @import("../math.zig");
const cam_mod = @import("../camera.zig");
const model = @import("model.zig");
const dfs_parser = @import("dfs_parser.zig");
const eval = @import("evaluator.zig");
const mesh_gen = @import("mesh_gen.zig");
const state_mod = @import("state.zig");
const scene_cache = @import("cache.zig");

pub const Stage = enum { idle, loading, ready, failed };
pub const Phase = enum { read, parse, compile, travel };

/// Seconds a rejection / "you are here" acknowledgement stays lit.
const FLASH_SEC: f32 = 2.2;
/// Walkable rectangles a single link can contribute from its linked scene.
const MAX_SCENE_WALK: usize = 96;
/// Doors must be at least this open before a stitched scene's floor becomes walkable.
const DOORS_WALKABLE: f32 = 0.82;

pub const Link = struct {
    name: []u8,
    label: []u8,
    /// Resolved scene file path (empty for resident links).
    path: []u8,
    parent: ?usize,
    local_pos: m.Vec3,
    local_rot: m.Vec3,
    /// Mount transform composed up to the primary scene's frame.
    world: m.Mat4,
    resident: bool,
    min_load_sec: f32,
    /// State var that closes the approach lane while >= 0.5 (empty = never).
    closed_var: []u8,
    /// Walkable floor opened by this link, in the primary frame (approach lane + linked scene bounds).
    approach: ?model.WalkRect = null,
    /// Linked scene's own walkable floor (`camera.bounds` + `.walkable`) in the primary frame.
    scene_walk: [MAX_SCENE_WALK]model.WalkRect = undefined,
    scene_walk_n: usize = 0,

    stage: Stage = .idle,
    phase: Phase = .read,
    elapsed: f32 = 0,
    progress: f32 = 0,
    offline: bool = false,
    flash_rejected: f32 = 0,
    flash_here: f32 = 0,
    stitch_seq: u32 = 0,
    err: ?[]u8 = null,

    source: ?[:0]u8 = null,
    scene: ?model.Scene = null,
    compiled: ?eval.CompiledWorkspace = null,

    fn deinit(self: *Link, gpa: Allocator) void {
        if (self.compiled) |*c| c.deinit();
        if (self.scene) |*s| s.deinit();
        if (self.source) |s| gpa.free(s);
        if (self.err) |e| gpa.free(e);
        gpa.free(self.name);
        gpa.free(self.label);
        gpa.free(self.path);
        gpa.free(self.closed_var);
        self.* = undefined;
    }
};

/// One stitched scene handed to `assemble`.
pub const Part = struct {
    name: []const u8,
    local_pos: m.Vec3,
    local_rot: m.Vec3,
    world: m.Mat4,
    /// Index into the same `parts` slice (parents must precede children), or null for the primary scene.
    parent: ?usize,
    scene: *const model.Scene,
    compiled: *const eval.CompiledWorkspace,
};

/// Host scene + stitched add-ons merged into one scene / one mesh.
pub const Composite = struct {
    scene: model.Scene,
    compiled: eval.CompiledWorkspace,

    pub fn deinit(self: *Composite) void {
        self.compiled.deinit();
        self.scene.deinit();
    }
};

fn transformControl(world: m.Mat4, ctrl: model.ControlDef) model.ControlDef {
    var out = ctrl;
    out.pos = world.transformPoint(ctrl.pos);
    if (ctrl.normal.lenSq() > 0.0001) {
        out.normal = world.transformDir(ctrl.normal).normalize();
    }
    return out;
}

/// Merge `parts` into `base`: concatenated geometry (node / material ids rebased, each part rooted under
/// a synthetic mount node so the parts' `.pos` / `.rot` animate relative to their mount), merged
/// materials / vars / lights / controls / computers. The result borrows node, material and expression
/// storage from `base_scene` and every part's scene: keep those alive while the composite is in use.
pub fn assemble(
    gpa: Allocator,
    base_scene: *const model.Scene,
    base_comp: *const eval.CompiledWorkspace,
    parts: []const Part,
) !Composite {
    var arena = std.heap.ArenaAllocator.init(gpa);
    errdefer arena.deinit();
    const a = arena.allocator();

    var verts: std.ArrayList(mesh_gen.Vertex) = .empty;
    errdefer verts.deinit(gpa);
    var idxs: std.ArrayList(u32) = .empty;
    errdefer idxs.deinit(gpa);
    var nodes: std.ArrayList(eval.RuntimeNode) = .empty;
    errdefer nodes.deinit(gpa);
    var screens: std.ArrayList(u32) = .empty;
    errdefer screens.deinit(gpa);
    var shadows: std.ArrayList(u32) = .empty;
    errdefer shadows.deinit(gpa);
    var glows: std.ArrayList(u32) = .empty;
    errdefer glows.deinit(gpa);

    var mats: std.ArrayList(model.Material) = .empty;
    var vars: std.ArrayList(model.VarDef) = .empty;
    var sims: std.ArrayList(model.SimVar) = .empty;
    var lights: std.ArrayList(model.PointLight) = .empty;
    var controls: std.ArrayList(model.ControlDef) = .empty;
    var computers: std.ArrayList(model.ComputerDef) = .empty;
    var mirror = base_scene.mirror;

    try verts.appendSlice(gpa, base_comp.vertices);
    try idxs.appendSlice(gpa, base_comp.indices);
    try nodes.appendSlice(gpa, base_comp.runtime_nodes);
    try screens.appendSlice(gpa, base_comp.screen_nodes);
    try shadows.appendSlice(gpa, base_comp.shadow_nodes);
    try glows.appendSlice(gpa, base_comp.glow_nodes);

    try mats.appendSlice(a, base_scene.materials);
    try vars.appendSlice(a, base_scene.vars);
    try sims.appendSlice(a, base_scene.sims);
    try lights.appendSlice(a, base_scene.lights);
    try controls.appendSlice(a, base_scene.controls);
    try computers.appendSlice(a, base_scene.computers);

    const mount_idx = try gpa.alloc(u32, parts.len);
    defer gpa.free(mount_idx);

    for (parts, 0..) |part, pi| {
        const comp = part.compiled;
        // Synthetic mount node: parts animate relative to where they were mounted.
        const mount_node = try a.create(model.SceneNode);
        mount_node.* = .{
            .name = try a.dupe(u8, part.name),
            .role = "addon_mount",
            .pos = .{ .constant = part.local_pos },
            .rot = .{ .constant = part.local_rot },
        };
        const mount: u32 = @intCast(nodes.items.len);
        mount_idx[pi] = mount;
        try nodes.append(gpa, .{
            .parent_idx = if (part.parent) |pp| mount_idx[pp] else null,
            .node = mount_node,
            .rep_pos = m.Vec3.zero,
            .rep_rot = m.Vec3.zero,
            .mat_id = 0,
        });

        const node_off: u32 = @intCast(nodes.items.len);
        const mat_off: u32 = @intCast(mats.items.len);
        const vert_off: u32 = @intCast(verts.items.len);
        const idx_off: u32 = @intCast(idxs.items.len);
        const node_off_f: f32 = @floatFromInt(node_off);
        const mat_off_f: f32 = @floatFromInt(mat_off);

        for (comp.runtime_nodes) |rn| {
            var nrn = rn;
            nrn.parent_idx = if (rn.parent_idx) |p| p + node_off else mount;
            nrn.mat_id = rn.mat_id + mat_off;
            if (rn.idx_count > 0) {
                nrn.idx_start = rn.idx_start + idx_off;
            }
            try nodes.append(gpa, nrn);
        }
        try verts.ensureUnusedCapacity(gpa, comp.vertices.len);
        for (comp.vertices) |v| {
            var nv = v;
            nv.ids[0] += node_off_f;
            nv.ids[1] += mat_off_f;
            verts.appendAssumeCapacity(nv);
        }
        try idxs.ensureUnusedCapacity(gpa, comp.indices.len);
        for (comp.indices) |ix| idxs.appendAssumeCapacity(ix + vert_off);
        for (comp.screen_nodes) |n| try screens.append(gpa, n + node_off);
        for (comp.shadow_nodes) |n| try shadows.append(gpa, n + node_off);
        for (comp.glow_nodes) |n| try glows.append(gpa, n + node_off);

        try mats.appendSlice(a, part.scene.materials);
        for (part.scene.vars) |vd| {
            var dup = false;
            for (vars.items) |ev| {
                if (std.mem.eql(u8, ev.name, vd.name)) {
                    dup = true;
                    break;
                }
            }
            if (!dup) try vars.append(a, vd);
        }
        try sims.appendSlice(a, part.scene.sims);
        for (part.scene.lights) |lt| {
            var nl = lt;
            switch (lt.pos) {
                .constant => |p| nl.pos = .{ .constant = part.world.transformPoint(p) },
                else => {}, // animated light positions stay in the part's local space
            }
            try lights.append(a, nl);
        }
        if (mirror == null) {
            if (part.scene.mirror) |part_mirror| {
                const origin = part.world.transformPoint(m.Vec3.zero);
                mirror = .{
                    .pos = part.world.transformPoint(part_mirror.pos),
                    .normal = part.world.transformPoint(part_mirror.normal).sub(origin).normalize(),
                };
            }
        }
        for (part.scene.controls) |ct| {
            var placed = transformControl(part.world, ct);
            if (placed.scope.len == 0 and !std.mem.startsWith(u8, part.name, "tile_") and !std.mem.startsWith(u8, part.name, "city_")) {
                placed.scope = try a.dupe(u8, part.name);
            }
            try controls.append(a, placed);
        }
        try computers.appendSlice(a, part.scene.computers);
    }

    var out_comp: eval.CompiledWorkspace = undefined;
    out_comp.gpa = gpa;
    out_comp.vertices = try verts.toOwnedSlice(gpa);
    errdefer gpa.free(out_comp.vertices);
    out_comp.indices = try idxs.toOwnedSlice(gpa);
    errdefer gpa.free(out_comp.indices);
    out_comp.runtime_nodes = try nodes.toOwnedSlice(gpa);
    errdefer gpa.free(out_comp.runtime_nodes);
    out_comp.screen_nodes = try screens.toOwnedSlice(gpa);
    errdefer gpa.free(out_comp.screen_nodes);
    out_comp.shadow_nodes = try shadows.toOwnedSlice(gpa);
    errdefer gpa.free(out_comp.shadow_nodes);
    out_comp.glow_nodes = try glows.toOwnedSlice(gpa);

    return .{
        .scene = .{
            .arena = arena,
            .name = base_scene.name,
            .description = base_scene.description,
            .duration = base_scene.duration,
            .loop = base_scene.loop,
            .camera = base_scene.camera,
            .spawns = base_scene.spawns,
            .controls = controls.items,
            .computers = computers.items,
            .protocol = base_scene.protocol,
            .walkable = base_scene.walkable,
            .addons = base_scene.addons,
            .remotes = base_scene.remotes,
            .tile_grid = base_scene.tile_grid,
            .mirror = mirror,
            .glances = base_scene.glances,
            .vars = vars.items,
            .sims = sims.items,
            .environment = base_scene.environment,
            .materials = mats.items,
            .lights = lights.items,
            .prefabs = base_scene.prefabs,
            .nodes = base_scene.nodes,
        },
        .compiled = out_comp,
    };
}

pub const SummonResult = enum {
    /// No link with that name in the active scene.
    unknown,
    /// Load stage started.
    started,
    /// Load stage already running.
    loading,
    /// Already stitched.
    ready,
    /// Resident link: you are already there.
    resident,
    /// Linked scene file is missing — the level is not connected. The summon is rejected.
    offline,
};

pub const StepResult = struct {
    /// The composite changed: re-upload the mesh and re-evaluate walkable bounds.
    stitched: bool = false,
    /// A link finished loading this step (label borrowed from the link; valid until the next `reset`).
    arrived_label: ?[]const u8 = null,
    /// A link failed to load this step.
    failed_label: ?[]const u8 = null,
};

pub const LoadingInfo = struct {
    label: []const u8,
    progress: f32,
    phase: Phase,
};

pub const LinkSet = struct {
    gpa: Allocator,
    links: std.ArrayList(Link) = .empty,
    composite: ?Composite = null,
    seq: u32 = 0,
    /// Set when a ready link was dropped; `step` rebuilds once base scene is known.
    dirty: bool = false,

    pub fn init(gpa: Allocator) LinkSet {
        return .{ .gpa = gpa };
    }

    pub fn deinit(self: *LinkSet) void {
        self.dropAll();
        self.links.deinit(self.gpa);
    }

    fn dropAll(self: *LinkSet) void {
        if (self.composite) |*c| c.deinit();
        self.composite = null;
        for (self.links.items) |*l| l.deinit(self.gpa);
        self.links.clearRetainingCapacity();
        self.seq = 0;
    }

    pub fn hasComposite(self: *const LinkSet) bool {
        return self.composite != null;
    }

    pub fn find(self: *const LinkSet, name: []const u8) ?usize {
        if (name.len == 0) return null;
        for (self.links.items, 0..) |*l, i| {
            if (std.mem.eql(u8, l.name, name)) return i;
        }
        return null;
    }

    pub fn stageOf(self: *const LinkSet, name: []const u8) ?Stage {
        const i = self.find(name) orelse return null;
        return self.links.items[i].stage;
    }

    pub fn labelOf(self: *const LinkSet, name: []const u8) []const u8 {
        const i = self.find(name) orelse return name;
        const l = &self.links.items[i];
        return if (l.label.len > 0) l.label else l.name;
    }

    /// Forget every link + the composite, then register the links declared by `scene` (the new primary scene).
    pub fn reset(
        self: *LinkSet,
        io: Io,
        scene: *const model.Scene,
        scene_path: ?[]const u8,
        state: *state_mod.StateStore,
    ) void {
        self.dropAll();
        // Runtime-only state (link flags, session-only toggles like a locked door) belongs to the old scene.
        state.dropEphemeral();
        self.register(io, scene, scene_path, null, m.Mat4.identity, state);
    }

    fn register(
        self: *LinkSet,
        io: Io,
        scene: *const model.Scene,
        scene_path: ?[]const u8,
        parent: ?usize,
        parent_world: m.Mat4,
        state: *state_mod.StateStore,
    ) void {
        for (scene.addons) |al| {
            if (self.find(al.name) != null) continue;
            self.registerOne(io, al, scene_path, parent, parent_world, state) catch {};
            if (al.auto) _ = self.summon(al.name, state);
        }
        // Distant remotes register as non-walkable links (no approach) and are auto-summoned by App.
        for (scene.remotes) |rem| {
            if (self.find(rem.name) != null) continue;
            const al = model.AddonLink{
                .name = rem.name,
                .label = if (rem.label.len > 0) rem.label else rem.name,
                .scene = rem.scene,
                .pos = rem.pos,
                .rot = rem.rot,
                .min_load_sec = rem.min_load_sec,
            };
            self.registerOne(io, al, scene_path, parent, parent_world, state) catch {};
        }
    }

    fn registerOne(
        self: *LinkSet,
        io: Io,
        al: model.AddonLink,
        scene_path: ?[]const u8,
        parent: ?usize,
        parent_world: m.Mat4,
        state: *state_mod.StateStore,
    ) !void {
        const world = parent_world.mul(m.Mat4.fromTRS(al.pos, al.rot, m.Vec3.one));

        const path: []u8 = if (al.resident or al.scene.len == 0)
            try self.gpa.dupe(u8, "")
        else
            try scene_cache.resolveScenePath(self.gpa, scene_path, al.scene);
        errdefer self.gpa.free(path);
        const name = try self.gpa.dupe(u8, al.name);
        errdefer self.gpa.free(name);
        const label = try self.gpa.dupe(u8, al.label);
        errdefer self.gpa.free(label);
        const closed_var = try self.gpa.dupe(u8, al.closed_var);
        errdefer self.gpa.free(closed_var);

        var link = Link{
            .name = name,
            .label = label,
            .path = path,
            .parent = parent,
            .local_pos = al.pos,
            .local_rot = al.rot,
            .world = world,
            .resident = al.resident,
            .min_load_sec = al.min_load_sec,
            .closed_var = closed_var,
            .offline = !al.resident and !fileExists(io, path),
        };
        // `.approach` is authored in the declaring scene's frame.
        if (al.has_approach) link.approach = rectToPrimary(parent_world, al.approach);
        if (al.resident) link.stage = .ready;
        try self.links.append(self.gpa, link);
        self.publish(state, self.links.items.len - 1);
    }

    /// Register an add-on declared at runtime (city tiles, etc.).
    pub fn registerExternal(
        self: *LinkSet,
        io: Io,
        al: model.AddonLink,
        scene_path: ?[]const u8,
        state: *state_mod.StateStore,
    ) !void {
        if (self.find(al.name) != null) return;
        try self.registerOne(io, al, scene_path, null, m.Mat4.identity, state);
    }

    /// Unload a previously ready/loading link (and any nested child links) and rebuild the composite if needed.
    pub fn dropLink(self: *LinkSet, name: []const u8, state: *state_mod.StateStore) void {
        const i = self.find(name) orelse return;
        // Recursively drop any nested links parented to this link first
        var ci: usize = 0;
        while (ci < self.links.items.len) : (ci += 1) {
            if (self.links.items[ci].parent == i and self.links.items[ci].stage != .idle) {
                var cname_buf: [128]u8 = undefined;
                const cname = std.fmt.bufPrint(&cname_buf, "{s}", .{self.links.items[ci].name}) catch continue;
                self.dropLink(cname, state);
            }
        }
        const l = &self.links.items[i];
        const was_ready = l.stage == .ready and !l.resident;
        l.stage = .idle;
        l.phase = .read;
        l.progress = 0;
        l.elapsed = 0;
        l.scene_walk_n = 0;
        if (was_ready) {
            // The live composite still points into this scene (var names, node
            // pointers). Freeing it here segfaults the next evaluate. `rebuild`
            // drops the payload once the composite no longer references it.
            self.dirty = true;
            self.seq += 1;
        } else {
            self.releaseIdlePayload(l);
        }
        self.publish(state, i);
    }

    /// Free a link's scene and mesh. Only safe once no composite references them.
    fn releaseIdlePayload(self: *LinkSet, l: *Link) void {
        if (l.compiled) |*c| c.deinit();
        l.compiled = null;
        if (l.scene) |*s| s.deinit();
        l.scene = null;
        if (l.source) |s| self.gpa.free(s);
        l.source = null;
    }

    fn releaseIdlePayloads(self: *LinkSet) void {
        for (self.links.items) |*l| {
            if (l.stage == .idle) self.releaseIdlePayload(l);
        }
    }

    /// Start the load stage for `name` (or acknowledge / reject it).
    pub fn summon(self: *LinkSet, name: []const u8, state: *state_mod.StateStore) SummonResult {
        const i = self.find(name) orelse return .unknown;
        const l = &self.links.items[i];
        if (l.resident) {
            l.flash_here = FLASH_SEC;
            self.publish(state, i);
            return .resident;
        }
        switch (l.stage) {
            .ready => return .ready,
            .loading => return .loading,
            .idle, .failed => {
                // Scene is still owned until rebuild swaps the composite out.
                if (l.scene != null or l.compiled != null) return .loading;
            },
        }
        if (l.offline) {
            l.flash_rejected = FLASH_SEC;
            self.publish(state, i);
            return .offline;
        }
        l.stage = .loading;
        l.phase = .read;
        l.elapsed = 0;
        l.progress = 0;
        if (l.err) |e| self.gpa.free(e);
        l.err = null;
        self.publish(state, i);
        return .started;
    }

    /// Advance flashes + load stages. At most one load phase per link per call.
    pub fn step(
        self: *LinkSet,
        io: Io,
        dt: f32,
        base_scene: *const model.Scene,
        base_comp: *const eval.CompiledWorkspace,
        state: *state_mod.StateStore,
    ) StepResult {
        var res = StepResult{};
        var any_ready = false;
        const seq_before = self.seq;

        var i: usize = 0;
        while (i < self.links.items.len) : (i += 1) {
            var changed = false;
            {
                const l = &self.links.items[i];
                if (l.flash_rejected > 0) {
                    l.flash_rejected = @max(l.flash_rejected - dt, 0);
                    if (l.flash_rejected == 0) changed = true;
                }
                if (l.flash_here > 0) {
                    l.flash_here = @max(l.flash_here - dt, 0);
                    if (l.flash_here == 0) changed = true;
                }
            }
            if (self.links.items[i].stage == .loading) {
                const outcome = self.stepLoading(io, i, dt);
                switch (outcome) {
                    .working => changed = true,
                    .ready => {
                        any_ready = true;
                        changed = true;
                    },
                    .failed => {
                        const fl = &self.links.items[i];
                        res.failed_label = if (fl.label.len > 0) fl.label else fl.name;
                        changed = true;
                    },
                }
            }
            if (changed) self.publish(state, i);
        }

        if (any_ready or self.dirty) {
            self.dirty = false;
            if (self.rebuild(base_scene, base_comp)) {
                res.stitched = true;
                for (self.links.items) |*l| {
                    if (l.stage == .ready and !l.resident and l.stitch_seq > seq_before) {
                        res.arrived_label = if (l.label.len > 0) l.label else l.name;
                    }
                }
                // Links declared by freshly stitched scenes become summonable (nested mounts).
                self.registerNested(io, seq_before, state);
                var k: usize = 0;
                while (k < self.links.items.len) : (k += 1) self.publish(state, k);
            } else {
                // Keep the retired scenes until a rebuild actually swaps the composite.
                self.dirty = true;
                for (self.links.items, 0..) |*l, li| {
                    if (l.stage == .ready and !l.resident and l.stitch_seq > seq_before) {
                        _ = self.failMsg(li, "could not stitch add-on into the active scene");
                        res.failed_label = if (l.label.len > 0) l.label else l.name;
                        self.publish(state, li);
                    }
                }
            }
        }
        return res;
    }

    const LoadOutcome = enum { working, ready, failed };

    fn stepLoading(self: *LinkSet, io: Io, i: usize, dt: f32) LoadOutcome {
        const l = &self.links.items[i];
        l.elapsed += dt;
        const time_p = if (l.min_load_sec > 0.001) m.clamp(l.elapsed / l.min_load_sec, 0.0, 1.0) else 1.0;
        var work_p: f32 = 0.0;

        switch (l.phase) {
            .read => {
                l.source = std.Io.Dir.cwd().readFileAllocOptions(io, l.path, self.gpa, .limited(4 * 1024 * 1024), .of(u8), 0) catch |err| {
                    return self.fail(i, "could not read", err);
                };
                l.phase = .parse;
                work_p = 0.2;
            },
            .parse => {
                work_p = 0.4;
                const src = l.source.?;
                var parsed = dfs_parser.parseScene(self.gpa, src, std.fs.path.basename(l.path)) catch |err| {
                    return self.fail(i, "parse failed", err);
                };
                switch (parsed) {
                    .ok => |sc| l.scene = sc,
                    .err => |*e| {
                        defer e.deinit();
                        return self.failMsg(i, e.diag.message);
                    },
                }
                self.gpa.free(src);
                l.source = null;
                l.phase = .compile;
            },
            .compile => {
                work_p = 0.7;
                l.compiled = eval.compileWorkspace(self.gpa, &l.scene.?) catch |err| {
                    return self.fail(i, "mesh build failed", err);
                };
                l.phase = .travel;
            },
            .travel => work_p = 1.0,
        }
        if (l.phase == .travel) work_p = 1.0;

        l.progress = @min(work_p, time_p);
        if (l.phase == .travel and time_p >= 1.0) {
            self.seq += 1;
            l.stage = .ready;
            l.stitch_seq = self.seq;
            l.progress = 1.0;
            linkSceneWalk(l);
            return .ready;
        }
        return .working;
    }

    fn fail(self: *LinkSet, i: usize, what: []const u8, err: anyerror) LoadOutcome {
        var buf: [256]u8 = undefined;
        const msg = std.fmt.bufPrint(&buf, "{s}: {s} ({s})", .{ self.links.items[i].name, what, @errorName(err) }) catch "add-on failed";
        return self.failMsg(i, msg);
    }

    fn failMsg(self: *LinkSet, i: usize, msg: []const u8) LoadOutcome {
        const l = &self.links.items[i];
        if (l.err) |e| self.gpa.free(e);
        l.err = self.gpa.dupe(u8, msg) catch null;
        if (l.source) |s| self.gpa.free(s);
        l.source = null;
        if (l.compiled) |*c| c.deinit();
        l.compiled = null;
        if (l.scene) |*s| s.deinit();
        l.scene = null;
        l.stage = .failed;
        l.progress = 0;
        return .failed;
    }

    fn linkSceneWalk(l: *Link) void {
        l.scene_walk_n = 0;
        const sc = &(l.scene orelse return);
        if (sc.camera.has_bounds) {
            l.scene_walk[0] = rectToPrimary(l.world, .{
                .min_x = sc.camera.bounds_min_x,
                .max_x = sc.camera.bounds_max_x,
                .min_z = sc.camera.bounds_min_z,
                .max_z = sc.camera.bounds_max_z,
            });
            l.scene_walk_n = 1;
        }
        for (sc.walkable) |r| {
            if (l.scene_walk_n >= MAX_SCENE_WALK) break;
            l.scene_walk[l.scene_walk_n] = rectToPrimary(l.world, r);
            l.scene_walk_n += 1;
        }
    }

    fn registerNested(self: *LinkSet, io: Io, seq_before: u32, state: *state_mod.StateStore) void {
        // Snapshot borrowable slices BEFORE any append: `register`/`registerOne` may grow
        // `links` and move Link values (invalidating pointers into them). Addon/remote
        // slices live in the scene arena and stay valid across that move.
        const Job = struct {
            parent: usize,
            world: m.Mat4,
            path: []u8,
            addons: []const model.AddonLink,
            remotes: []const model.RemoteDef,
        };
        var jobs: std.ArrayList(Job) = .empty;
        defer {
            for (jobs.items) |j| self.gpa.free(j.path);
            jobs.deinit(self.gpa);
        }
        for (self.links.items, 0..) |*l, i| {
            if (l.stage != .ready or l.resident or l.scene == null or l.stitch_seq <= seq_before) continue;
            const sc = &l.scene.?;
            const path = self.gpa.dupe(u8, l.path) catch continue;
            jobs.append(self.gpa, .{
                .parent = i,
                .world = l.world,
                .path = path,
                .addons = sc.addons,
                .remotes = sc.remotes,
            }) catch {
                self.gpa.free(path);
                continue;
            };
        }
        for (jobs.items) |j| {
            for (j.addons) |al| {
                if (self.find(al.name)) |existing_idx| {
                    var el = &self.links.items[existing_idx];
                    el.parent = j.parent;
                    el.local_pos = al.pos;
                    el.local_rot = al.rot;
                    el.world = j.world.mul(m.Mat4.fromTRS(al.pos, al.rot, m.Vec3.one));
                    el.approach = if (al.has_approach) rectToPrimary(j.world, al.approach) else null;
                    if (al.auto) _ = self.summon(al.name, state);
                    continue;
                }
                self.registerOne(io, al, j.path, j.parent, j.world, state) catch {};
                if (al.auto) _ = self.summon(al.name, state);
            }
            for (j.remotes) |rem| {
                if (self.find(rem.name) != null) continue;
                const al = model.AddonLink{
                    .name = rem.name,
                    .label = if (rem.label.len > 0) rem.label else rem.name,
                    .scene = rem.scene,
                    .pos = rem.pos,
                    .rot = rem.rot,
                    .min_load_sec = rem.min_load_sec,
                };
                self.registerOne(io, al, j.path, j.parent, j.world, state) catch {};
            }
        }
    }

    /// Rebuild the composite from every stitched link (ordered by stitch sequence).
    fn rebuild(self: *LinkSet, base_scene: *const model.Scene, base_comp: *const eval.CompiledWorkspace) bool {
        var order: std.ArrayList(usize) = .empty;
        defer order.deinit(self.gpa);
        for (self.links.items, 0..) |*l, i| {
            if (l.stage == .ready and !l.resident and l.scene != null and l.compiled != null) {
                order.append(self.gpa, i) catch return false;
            }
        }
        std.mem.sort(usize, order.items, self, struct {
            fn lessThan(ctx: *LinkSet, a: usize, b: usize) bool {
                return ctx.links.items[a].stitch_seq < ctx.links.items[b].stitch_seq;
            }
        }.lessThan);

        if (order.items.len == 0) {
            if (self.composite) |*old| old.deinit();
            self.composite = null;
            self.releaseIdlePayloads();
            return true;
        }

        var parts = self.gpa.alloc(Part, order.items.len) catch return false;
        defer self.gpa.free(parts);
        for (order.items, 0..) |li, pi| {
            const l = &self.links.items[li];
            // Parent part index (parents are stitched before their children)
            var parent_part: ?usize = null;
            if (l.parent) |pl| {
                for (order.items[0..pi], 0..) |oli, opi| {
                    if (oli == pl) parent_part = opi;
                }
            }
            parts[pi] = .{
                .name = l.name,
                .local_pos = l.local_pos,
                .local_rot = l.local_rot,
                .world = l.world,
                .parent = parent_part,
                .scene = &l.scene.?,
                .compiled = &l.compiled.?,
            };
        }

        const next = assemble(self.gpa, base_scene, base_comp, parts) catch return false;
        if (self.composite) |*old| old.deinit();
        self.composite = next;
        self.releaseIdlePayloads();
        return true;
    }

    /// Innermost stitched interior containing this floor point, or the host (`""`).
    /// The skiff cockpit is only the active scope while boarded — you enter it by sitting, not by standing in the hull.
    pub fn scopeAt(self: *const LinkSet, x: f32, z: f32, boarded: bool) []const u8 {
        // Only scenes that actually mount a cockpit treat "boarded" as that cabin.
        // Open space keeps the host scope so hailing and landing stay reachable.
        if (boarded and self.find("skiff_cockpit") != null) return "skiff_cockpit";
        var best_name: []const u8 = "";
        var best_area: f32 = 1e18;
        for (self.links.items) |*l| {
            if (l.stage != .ready or l.resident) continue;
            if (std.mem.eql(u8, l.name, "skiff_cockpit") or std.mem.startsWith(u8, l.name, "tile_") or std.mem.startsWith(u8, l.name, "city_")) continue;
            var area: f32 = 0;
            var inside = false;
            for (l.scene_walk[0..l.scene_walk_n]) |r| {
                if (x < r.min_x or x > r.max_x or z < r.min_z or z > r.max_z) continue;
                inside = true;
                area = @max(area, @abs(r.max_x - r.min_x) * @abs(r.max_z - r.min_z));
            }
            if (inside and area < best_area and area > 0.05) {
                best_area = area;
                best_name = l.name;
            }
        }
        return best_name;
    }

    /// Walkable rectangles opened by stitched links whose doors are open (primary frame).
    pub fn walkRects(self: *const LinkSet, state: *const state_mod.StateStore, out: []cam_mod.WalkBounds) usize {
        var n: usize = 0;
        for (self.links.items) |*l| {
            if (l.stage != .ready or l.resident) continue;
            var key_buf: [128]u8 = undefined;
            const key = std.fmt.bufPrint(&key_buf, "{s}_doors", .{l.name}) catch continue;
            if ((state.lookupSmooth(key) orelse 0.0) < DOORS_WALKABLE) continue;
            const lane_closed = l.closed_var.len > 0 and state.get(l.closed_var) >= 0.5;
            if (l.approach) |r| {
                if (!lane_closed) n = pushRect(out, n, r);
            }
            for (l.scene_walk[0..l.scene_walk_n]) |r| n = pushRect(out, n, r);
        }
        return n;
    }

    fn pushRect(out: []cam_mod.WalkBounds, n: usize, r: model.WalkRect) usize {
        if (n >= out.len) return n;
        out[n] = .{
            .min_x = r.min_x,
            .max_x = r.max_x,
            .min_z = r.min_z,
            .max_z = r.max_z,
            .y0 = r.y0,
            .y1 = r.y1,
            .ramp_axis = r.ramp_axis,
        };
        return n + 1;
    }

    pub fn loadingInfo(self: *const LinkSet) ?LoadingInfo {
        for (self.links.items) |*l| {
            if (l.stage == .loading) {
                return .{
                    .label = if (l.label.len > 0) l.label else l.name,
                    .progress = l.progress,
                    .phase = l.phase,
                };
            }
        }
        return null;
    }

    /// Publish a link's runtime state vars (non-persistent).
    fn publish(self: *LinkSet, state: *state_mod.StateStore, i: usize) void {
        const l = &self.links.items[i];
        const ready = l.stage == .ready;
        setVar(state, l.name, "_loading", if (l.stage == .loading) 1.0 else 0.0, true);
        setVar(state, l.name, "_ready", if (ready) 1.0 else 0.0, true);
        setVar(state, l.name, "_offline", if (l.offline) 1.0 else 0.0, true);
        setVar(state, l.name, "_rejected", if (l.flash_rejected > 0) 1.0 else 0.0, true);
        setVar(state, l.name, "_here", if (l.flash_here > 0) 1.0 else 0.0, true);
        setVar(state, l.name, "_progress", l.progress, true);
        // Doors glide open (smoothed by the state store) once stitched; otherwise they snap shut.
        const doors_open = ready and !l.resident;
        setVar(state, l.name, "_doors", if (doors_open) 1.0 else 0.0, !doors_open);
    }
};

fn setVar(state: *state_mod.StateStore, name: []const u8, comptime suffix: []const u8, val: f32, instant: bool) void {
    var buf: [128]u8 = undefined;
    const key = std.fmt.bufPrint(&buf, "{s}" ++ suffix, .{name}) catch return;
    state.setRuntime(key, val, instant) catch {};
}

/// Mark exactly one link in a destination group as current.
pub fn publishCurrentLinkGroup(
    state: *state_mod.StateStore,
    names: []const []const u8,
    current: []const u8,
) void {
    for (names) |name| {
        setVar(state, name, "_current", if (std.mem.eql(u8, name, current)) 1.0 else 0.0, true);
    }
}

fn fileExists(io: Io, path: []const u8) bool {
    if (path.len == 0) return false;
    const f = Io.Dir.cwd().openFile(io, path, .{}) catch return false;
    f.close(io);
    return true;
}

/// Axis-aligned bounds, after mapping the floor rectangle `r` through `xf` (yaw rotations only matter
/// in 90° steps, which is how mounts are authored).
fn rectToPrimary(xf: m.Mat4, r: model.WalkRect) model.WalkRect {
    const c = [4]m.Vec3{
        xf.transformPoint(m.Vec3.init(r.min_x, r.y0, r.min_z)),
        xf.transformPoint(m.Vec3.init(r.max_x, r.y0, r.min_z)),
        xf.transformPoint(m.Vec3.init(r.min_x, r.y0, r.max_z)),
        xf.transformPoint(m.Vec3.init(r.max_x, r.y0, r.max_z)),
    };
    var out = model.WalkRect{
        .min_x = c[0].x,
        .max_x = c[0].x,
        .min_z = c[0].z,
        .max_z = c[0].z,
        .y0 = c[0].y,
        .y1 = c[0].y,
        .ramp_axis = 0,
    };
    for (c[1..]) |p| {
        out.min_x = @min(out.min_x, p.x);
        out.max_x = @max(out.max_x, p.x);
        out.min_z = @min(out.min_z, p.z);
        out.max_z = @max(out.max_z, p.z);
    }
    if (r.ramp_axis == 1 or r.ramp_axis == 2) {
        const mid_x = 0.5 * (r.min_x + r.max_x);
        const mid_z = 0.5 * (r.min_z + r.max_z);
        const p0 = if (r.ramp_axis == 1)
            xf.transformPoint(m.Vec3.init(r.min_x, r.y0, mid_z))
        else
            xf.transformPoint(m.Vec3.init(mid_x, r.y0, r.min_z));
        const p1 = if (r.ramp_axis == 1)
            xf.transformPoint(m.Vec3.init(r.max_x, r.y1, mid_z))
        else
            xf.transformPoint(m.Vec3.init(mid_x, r.y1, r.max_z));
        if (@abs(p1.x - p0.x) >= @abs(p1.z - p0.z)) {
            out.ramp_axis = 1;
            if (p0.x <= p1.x) {
                out.y0 = p0.y;
                out.y1 = p1.y;
            } else {
                out.y0 = p1.y;
                out.y1 = p0.y;
            }
        } else {
            out.ramp_axis = 2;
            if (p0.z <= p1.z) {
                out.y0 = p0.y;
                out.y1 = p1.y;
            } else {
                out.y0 = p1.y;
                out.y1 = p0.y;
            }
        }
    }
    return out;
}

const test_host_src: [:0]const u8 =
    \\.{
    \\    .space = 1,
    \\    .name = "Host",
    \\    .materials = .{ .plain = .{ .albedo = .{ 0.5, 0.5, 0.5 } } },
    \\    .vars = .{ .pulse = 0.5 },
    \\    .lights = .{ .{ .name = "host_light", .pos = .{ 0, 2, 0 } } },
    \\    .controls = .{ .{ .name = "host_btn", .label = "Host", .set_var = .host_flag, .pos = .{ 1, 1, 1 } } },
    \\    .addons = .{
    \\        .{ .name = "car", .label = "CAR", .scene = "car.dfs", .pos = .{ 3, 0, -2 }, .rot = .{ 0, -90, 0 }, .approach = .{ 1.0, 3.0, -2.5, -1.5 } },
    \\        .{ .name = "here", .resident = true },
    \\    },
    \\    .nodes = .{ .{ .name = "slab", .shape = .{ .box = .{ .dim = .{ 1, 1, 1 } } }, .material = .plain } },
    \\}
;

const test_car_src: [:0]const u8 =
    \\.{
    \\    .space = 1,
    \\    .name = "Car",
    \\    .camera = .{ .mode = .walk, .bounds = .{ -0.8, 0.8, -2.0, 0.2 } },
    \\    .materials = .{
    \\        .steel = .{ .albedo = .{ 0.6, 0.6, 0.6 } },
    \\        .glow = .{ .albedo = .{ 1, 1, 1 }, .emission = .{ 1, 1, 1 } },
    \\    },
    \\    .vars = .{ .pulse = 0.25, .car_doors = 1.0 },
    \\    .sims = .{ .{ .name = "car_level", .active_when = "pulse", .rate = 0.1, .max = 1.0 } },
    \\    .lights = .{ .{ .name = "car_light", .pos = .{ 0, 2, -1 } } },
    \\    .controls = .{ .{ .name = "deck_btn", .label = "Deck", .addon = .deck_a, .pos = .{ 0, 1, -1 }, .normal = .{ 0, 0, 1 } } },
    \\    .nodes = .{
    \\        .{ .name = "floor", .shape = .{ .box = .{ .dim = .{ 2, 0.1, 2 } } }, .material = .steel },
    \\        .{ .name = "grp", .children = .{ .{ .shape = .{ .box = .{ .dim = .{ 1, 1, 1 } } }, .material = .glow } } },
    \\    },
    \\}
;

fn testParse(src: [:0]const u8, label: []const u8) !model.Scene {
    var res = try dfs_parser.parseScene(std.testing.allocator, src, label);
    switch (res) {
        .ok => |sc| return sc,
        .err => |*e| {
            defer e.deinit();
            std.debug.print("test parse error: {s}\n", .{e.diag.message});
            return error.TestUnexpectedResult;
        },
    }
}

test "assemble stitches a mounted add-on: rebased ids, merged materials, transformed controls and lights" {
    const gpa = std.testing.allocator;
    var host = try testParse(test_host_src, "host.dfs");
    defer host.deinit();
    var car = try testParse(test_car_src, "car.dfs");
    defer car.deinit();
    var host_c = try eval.compileWorkspace(gpa, &host);
    defer host_c.deinit();
    var car_c = try eval.compileWorkspace(gpa, &car);
    defer car_c.deinit();

    const world = m.Mat4.fromTRS(m.Vec3.init(3, 0, -2), m.Vec3.init(0, -90, 0), m.Vec3.one);
    const parts = [_]Part{.{
        .name = "car",
        .local_pos = m.Vec3.init(3, 0, -2),
        .local_rot = m.Vec3.init(0, -90, 0),
        .world = world,
        .parent = null,
        .scene = &car,
        .compiled = &car_c,
    }};
    var comp = try assemble(gpa, &host, &host_c, &parts);
    defer comp.deinit();

    // Geometry: host + car, one synthetic mount node in between.
    try std.testing.expectEqual(host_c.vertices.len + car_c.vertices.len, comp.compiled.vertices.len);
    try std.testing.expectEqual(host_c.indices.len + car_c.indices.len, comp.compiled.indices.len);
    try std.testing.expectEqual(host_c.runtime_nodes.len + 1 + car_c.runtime_nodes.len, comp.compiled.runtime_nodes.len);

    const mount = host_c.runtime_nodes.len;
    try std.testing.expectEqualStrings("car", comp.compiled.runtime_nodes[mount].node.name);
    try std.testing.expectEqual(@as(?u32, null), comp.compiled.runtime_nodes[mount].parent_idx);
    // The car's root nodes hang off the mount; every parent precedes its child.
    for (comp.compiled.runtime_nodes[mount + 1 ..], mount + 1..) |rn, ni| {
        try std.testing.expect(rn.parent_idx != null);
        try std.testing.expect(rn.parent_idx.? < ni);
    }
    try std.testing.expectEqual(@as(?u32, @intCast(mount)), comp.compiled.runtime_nodes[mount + 1].parent_idx);

    // Every vertex references a valid node + material; the car's glow material is rebased past the host's.
    const n_nodes: f32 = @floatFromInt(comp.compiled.runtime_nodes.len);
    const n_mats: f32 = @floatFromInt(comp.scene.materials.len);
    var max_mat: f32 = 0;
    for (comp.compiled.vertices) |v| {
        try std.testing.expect(v.ids[0] < n_nodes);
        try std.testing.expect(v.ids[1] < n_mats);
        max_mat = @max(max_mat, v.ids[1]);
    }
    try std.testing.expectEqual(host.materials.len + car.materials.len, comp.scene.materials.len);
    try std.testing.expectEqual(@as(f32, @floatFromInt(host.materials.len + car.materials.len - 1)), max_mat);

    // Indices stay in range.
    for (comp.compiled.indices) |ix| try std.testing.expect(ix < comp.compiled.vertices.len);

    // Controls: host first (indices stable), car control moved into the host frame.
    try std.testing.expectEqual(@as(usize, 2), comp.scene.controls.len);
    try std.testing.expectEqualStrings("host_btn", comp.scene.controls[0].name);
    const deck = comp.scene.controls[1];
    try std.testing.expectEqual(model.ControlKind.summon, deck.kind);
    try std.testing.expectApproxEqAbs(@as(f32, 4.0), deck.pos.x, 1e-4);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), deck.pos.y, 1e-4);
    try std.testing.expectApproxEqAbs(@as(f32, -2.0), deck.pos.z, 1e-4);
    try std.testing.expectApproxEqAbs(@as(f32, -1.0), deck.normal.x, 1e-4);

    // Lights: car light transformed (0,2,-1) -> (4,2,-2); vars merged without duplicating `pulse`.
    try std.testing.expectEqual(@as(usize, 2), comp.scene.lights.len);
    const lp = comp.scene.lights[1].pos.constant;
    try std.testing.expectApproxEqAbs(@as(f32, 4.0), lp.x, 1e-4);
    try std.testing.expectApproxEqAbs(@as(f32, -2.0), lp.z, 1e-4);
    try std.testing.expectEqual(@as(usize, 2), comp.scene.vars.len);
    try std.testing.expectEqualStrings("pulse", comp.scene.vars[0].name);
    try std.testing.expectEqualStrings("car_doors", comp.scene.vars[1].name);

    // Runtime sims ride along with the part scene.
    try std.testing.expectEqual(@as(usize, 1), comp.scene.sims.len);
    try std.testing.expectEqualStrings("car_level", comp.scene.sims[0].name);

    // The composite evaluates like any scene.
    var frame = eval.FrameState.init(gpa);
    defer frame.deinit();
    try frame.evaluate(&comp.scene, &comp.compiled, null, .{
        .pos = m.Vec3.zero,
        .right = m.Vec3.init(1, 0, 0),
        .up = m.Vec3.init(0, 1, 0),
        .fwd = m.Vec3.init(0, 0, -1),
        .fov_deg = 60,
        .fov_tan = 0.577,
    }, 0.0);
    try std.testing.expectEqual(comp.compiled.runtime_nodes.len, frame.world_mats.items.len);
    // Car floor (local origin) lands at the mount point in the host frame.
    const floor_pos = frame.world_mats.items[mount + 1].transformPoint(m.Vec3.zero);
    try std.testing.expectApproxEqAbs(@as(f32, 3.0), floor_pos.x, 1e-4);
    try std.testing.expectApproxEqAbs(@as(f32, -2.0), floor_pos.z, 1e-4);
}

test "link set registers links, publishes state, rejects offline links and acknowledges resident ones" {
    const gpa = std.testing.allocator;
    var host = try testParse(test_host_src, "host.dfs");
    defer host.deinit();

    var state = state_mod.StateStore.init(gpa);
    defer state.deinit();
    var set = LinkSet.init(gpa);
    defer set.deinit();

    // Nothing named "workspaces/missing_dir/car.dfs" exists -> `car` is offline.
    set.reset(std.testing.io, &host, "workspaces/missing_dir/host.dfs", &state);
    try std.testing.expectEqual(@as(usize, 2), set.links.items.len);
    try std.testing.expect(state.isSatisfied("car_offline"));
    try std.testing.expect(!state.isSatisfied("car_ready"));
    try std.testing.expect(state.isSatisfied("here_ready"));
    try std.testing.expect(state.entries.items.len > 0);
    for (state.entries.items) |e| try std.testing.expect(e.ephemeral);

    try std.testing.expectEqual(SummonResult.unknown, set.summon("nope", &state));
    try std.testing.expectEqual(SummonResult.offline, set.summon("car", &state));
    try std.testing.expect(state.isSatisfied("car_rejected"));
    try std.testing.expectEqual(SummonResult.resident, set.summon("here", &state));
    try std.testing.expect(state.isSatisfied("here_here"));
    try std.testing.expect(!state.isSatisfied("car_loading"));

    // The rejection flash expires on its own.
    var comp_dummy = try eval.compileWorkspace(gpa, &host);
    defer comp_dummy.deinit();
    for (0..40) |_| _ = set.step(std.testing.io, 0.1, &host, &comp_dummy, &state);
    try std.testing.expect(!state.isSatisfied("car_rejected"));
    try std.testing.expect(!state.isSatisfied("here_here"));
}

test "current link group keeps exactly one destination selected" {
    const gpa = std.testing.allocator;
    var state = state_mod.StateStore.init(gpa);
    defer state.deinit();

    publishCurrentLinkGroup(&state, &.{ "deck_a", "deck_b" }, "deck_a");
    try std.testing.expect(state.isSatisfied("deck_a_current"));
    try std.testing.expect(!state.isSatisfied("deck_b_current"));

    publishCurrentLinkGroup(&state, &.{ "deck_a", "deck_b" }, "deck_b");
    try std.testing.expect(!state.isSatisfied("deck_a_current"));
    try std.testing.expect(state.isSatisfied("deck_b_current"));
    for (state.entries.items) |entry| try std.testing.expect(entry.ephemeral);
}

test "dropping a stitched link keeps its scene until the composite is rebuilt" {
    const gpa = std.testing.allocator;
    var host = try testParse(test_host_src, "host.dfs");
    defer host.deinit();
    var host_c = try eval.compileWorkspace(gpa, &host);
    defer host_c.deinit();

    var state = state_mod.StateStore.init(gpa);
    defer state.deinit();
    var set = LinkSet.init(gpa);
    defer set.deinit();

    const name = try gpa.dupe(u8, "car");
    const label = try gpa.dupe(u8, "CAR");
    const path = try gpa.dupe(u8, "car.dfs");
    const closed_var = try gpa.dupe(u8, "");
    var car = try testParse(test_car_src, "car.dfs");
    var car_c = try eval.compileWorkspace(gpa, &car);
    var handed = false;
    defer if (!handed) {
        gpa.free(name);
        gpa.free(label);
        gpa.free(path);
        gpa.free(closed_var);
        car_c.deinit();
        car.deinit();
    };
    try set.links.append(gpa, .{
        .name = name,
        .label = label,
        .path = path,
        .parent = null,
        .local_pos = m.Vec3.zero,
        .local_rot = m.Vec3.zero,
        .world = m.Mat4.identity,
        .resident = false,
        .min_load_sec = 0,
        .closed_var = closed_var,
        .stage = .ready,
        .stitch_seq = 1,
        .scene = car,
        .compiled = car_c,
    });
    handed = true;
    set.seq = 1;
    set.dirty = true;
    try std.testing.expect(set.step(std.testing.io, 0.016, &host, &host_c, &state).stitched);
    try std.testing.expectEqualStrings("car_doors", set.composite.?.scene.vars[1].name);

    set.dropLink("car", &state);
    try std.testing.expect(set.links.items[0].scene != null);
    try std.testing.expectEqualStrings("car_doors", set.composite.?.scene.vars[1].name);

    var frame = eval.FrameState.init(gpa);
    defer frame.deinit();
    const cam = cam_mod.CameraBasis{
        .pos = m.Vec3.zero,
        .right = m.Vec3.init(1, 0, 0),
        .up = m.Vec3.init(0, 1, 0),
        .fwd = m.Vec3.init(0, 0, -1),
        .fov_deg = 60,
        .fov_tan = 0.577,
    };
    try frame.evaluateWithState(&set.composite.?.scene, &set.composite.?.compiled, null, cam, 0.0, &state);

    _ = set.step(std.testing.io, 0.016, &host, &host_c, &state);
    try std.testing.expect(set.composite == null);
    try std.testing.expect(set.links.items[0].scene == null);
}

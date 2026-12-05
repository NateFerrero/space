const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const m = @import("math.zig");
const host = @import("platform/host.zig");
const audio = @import("platform/audio.zig");
const FileWatcher = @import("platform/watch.zig").FileWatcher;
const gpu = @import("render/gpu.zig");
const Renderer = @import("render/renderer.zig").Renderer;
const RenderConfig = @import("render/renderer.zig").RenderConfig;
const Camera = @import("camera.zig").Camera;
const CameraInput = @import("camera.zig").CameraInput;
const FontAtlas = @import("ui/font.zig").FontAtlas;
const Theme = @import("ui/theme.zig").Theme;
const UiCtx = @import("ui/core.zig").UiCtx;
const Rect = @import("ui/draw.zig").Rect;
const perf_hud = @import("ui/perf_hud.zig");

const model = @import("scene/model.zig");
const dfs_parser = @import("scene/dfs_parser.zig");
const eval = @import("scene/evaluator.zig");
const scene_cache = @import("scene/cache.zig");
const SceneCache = scene_cache.SceneCache;
const transition_mod = @import("transition.zig");
const SceneTransition = transition_mod.SceneTransition;
const tablet_mod = @import("tablet/tablet.zig");
const Tablet = tablet_mod.Tablet;
const protocol_mod = @import("protocol.zig");
const addon_mod = @import("scene/addon.zig");
const remote_mod = @import("scene/remote.zig");
const tiles_mod = @import("scene/tiles.zig");
const vehicle_mod = @import("vehicle.zig");
const bank_mod = @import("bank.zig");
const avatar_mod = @import("avatar.zig");
const cam_mod = @import("camera.zig");
const save_mod = @import("save.zig");

fn transformDir(mat: m.Mat4, v: m.Vec3) m.Vec3 {
    const r = mat.mulVec4(m.Vec4.fromVec3(v, 0));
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

const fallback_dfs: [:0]const u8 =
    \\.{
    \\    .space = 1,
    \\    .name = "Fallback Desk",
    \\    .materials = .{ .wood = .{ .albedo = .{ 0.42, 0.26, 0.15 }, .pattern = .wood } },
    \\    .nodes = .{ .{ .shape = .{ .bevel_box = .{ .dim = .{ 1.6, 0.04, 0.8 }, .bevel = 0.006 } }, .pos = .{ 0, 0.74, 0 }, .material = .wood } },
    \\}
;

const PendingLoad = struct {
    path: []u8,
    preserve_camera: bool,
};

pub const App = struct {
    gpa: Allocator,
    io: Io,
    host_handle: ?*host.Host = null,

    renderer: Renderer = .{},
    render_cfg: RenderConfig = .{},
    watcher: FileWatcher,
    font_atlas: ?FontAtlas = null,
    ui: UiCtx,
    tablet: *Tablet,
    host_style: host.HostStyle = .{
        .is_dark = true,
        .accent_r = 0.92,
        .accent_g = 0.62,
        .accent_b = 0.24,
        .accent_a = 1.0,
        .text_scale = 1.0,
    },

    camera: Camera = .{},
    scene: ?model.Scene = null,
    compiled: ?eval.CompiledWorkspace = null,
    frame_state: eval.FrameState,
    state: protocol_mod.StateStore,
    scene_cache: SceneCache,
    /// Add-on links of the active scene (lift car, deck lobbies, ...): summoned, loaded, stitched on demand.
    links: addon_mod.LinkSet,
    tiles: tiles_mod.TileStreamer,
    settings: avatar_mod.Settings = .{},
    settings_page: bool = false,
    avatar_ready: bool = false,
    cockpit_ready: bool = false,
    /// Compiled skiff cabin, drawn around the pilot once they fly clear of the berth.
    pit_scene: ?model.Scene = null,
    pit_compiled: ?eval.CompiledWorkspace = null,
    pit_frame: eval.FrameState = undefined,
    pit_ready: bool = false,
    /// True once the exterior is open and the pilot is flying the skiff.
    egress_flight: bool = false,
    /// Edge-detect boarding so we snap into / out of the cockpit seat once.
    prev_boarded: bool = false,
    bank_session: bank_mod.Session = .{},
    /// Accumulated in-game hours for Quincy's 10.7h orbit.
    world_time_h: f32 = 0.0,
    current_source_hash: u64 = 0,
    transition: ?SceneTransition = null,
    hovered_control_idx: ?usize = null,
    active_computer_idx: ?usize = null,
    guide_collapsed: bool = false,
    press_ctrl_idx: ?usize = null,
    press_x: f32 = 0,
    press_y: f32 = 0,

    initial_path: ?[]u8 = null,
    current_path: ?[]u8 = null,
    save_path: ?[]u8 = null,
    pending_load: ?PendingLoad = null,
    discovered_workspaces: std.ArrayList([]u8) = .empty,

    scene_time: f32 = 0.0,
    ui_time: f32 = 0.0,
    paused: bool = false,
    last_frame_sec: f64 = 0.0,
    perf: perf_hud.PerfHistory = .{},
    show_perf_hud: bool = false,
    show_help_modal: bool = false,
    show_hud_bar: bool = true,
    overlay_open: bool = false,

    logical_w: f32 = 1360,
    logical_h: f32 = 840,
    fb_w: i32 = 1360,
    fb_h: i32 = 840,

    error_msg: ?[]u8 = null,
    toast_msg: ?[]u8 = null,
    toast_ttl: f32 = 0.0,

    pointer_locked: bool = false,
    cursor_hover_anim: f32 = 0.0,
    cursor_press_anim: f32 = 0.0,
    last_dt: f32 = 0.016,
    drag_button: i32 = 0,
    last_drag_x: f32 = 0,
    last_drag_y: f32 = 0,
    pending_look_dx: f32 = 0,
    pending_look_dy: f32 = 0,
    pending_pan_dx: f32 = 0,
    pending_pan_dy: f32 = 0,
    pending_zoom: f32 = 0,

    key_w: bool = false,
    key_a: bool = false,
    key_s: bool = false,
    key_d: bool = false,
    key_q: bool = false,
    key_e: bool = false,
    key_left: bool = false,
    key_right: bool = false,
    key_up: bool = false,
    key_down: bool = false,
    key_shift: bool = false,
    key_space: bool = false,
    jump_pressed: bool = false,

    pub fn init(gpa: Allocator, io: Io, initial_scene_opt: ?[]const u8) !App {
        return initWithSave(gpa, io, initial_scene_opt, null);
    }

    pub fn initWithSave(gpa: Allocator, io: Io, initial_scene_opt: ?[]const u8, save_path_opt: ?[]const u8) !App {
        gpu.df_time_setup();
        const tab = try Tablet.create(gpa);

        var app = App{
            .gpa = gpa,
            .io = io,
            .watcher = FileWatcher.init(gpa),
            .ui = UiCtx.init(gpa),
            .tablet = tab,
            .frame_state = eval.FrameState.init(gpa),
            .pit_frame = eval.FrameState.init(gpa),
            .state = protocol_mod.StateStore.init(gpa),
            .scene_cache = SceneCache.init(gpa, 1, 8 * 1024 * 1024),
            .links = addon_mod.LinkSet.init(gpa),
            .tiles = tiles_mod.TileStreamer.init(gpa),
        };
        errdefer app.deinit();

        if (initial_scene_opt) |p| {
            app.initial_path = try gpa.dupe(u8, p);
        }
        if (save_path_opt) |sp| {
            app.save_path = try gpa.dupe(u8, sp);
            _ = save_mod.loadStateFromDisk(gpa, io, sp, &app.state) catch |err| blk: {
                std.debug.print("space: warning: could not load save '{s}': {s}\n", .{ sp, @errorName(err) });
                break :blk false;
            };
        }
        vehicle_mod.seedEconomy(&app.state);
        bank_mod.seedDefaults(&app.state);
        app.loadSettingsFromState();
        app.scanWorkspaces();
        return app;
    }

    pub fn deinit(self: *App) void {
        if (self.transition) |*tr| {
            tr.deinit();
            self.transition = null;
        }
        if (self.pending_load) |pl| {
            self.gpa.free(pl.path);
            self.pending_load = null;
        }
        if (self.renderer.initialized) {
            if (self.host_handle) |hh| {
                if (host.df_host_make_current(hh)) {
                    self.renderer.deinit();
                }
            } else {
                self.renderer.deinit();
            }
        }
        self.watcher.deinit();
        if (self.font_atlas) |*fa| fa.deinit();
        self.scene_cache.deinit();
        self.links.deinit();
        if (self.compiled) |*c| c.deinit();
        if (self.scene) |*s| s.deinit();
        if (self.pit_compiled) |*c| c.deinit();
        if (self.pit_scene) |*s| s.deinit();
        self.pit_frame.deinit();
        self.frame_state.deinit();
        self.state.deinit();
        for (self.discovered_workspaces.items) |p| self.gpa.free(p);
        self.discovered_workspaces.deinit(self.gpa);
        if (self.initial_path) |p| self.gpa.free(p);
        if (self.current_path) |p| self.gpa.free(p);
        if (self.save_path) |p| self.gpa.free(p);
        if (self.error_msg) |e| self.gpa.free(e);
        if (self.toast_msg) |t| self.gpa.free(t);
        self.tablet.destroy();
        self.ui.deinit();
    }

    fn scanWorkspaces(self: *App) void {
        for (self.discovered_workspaces.items) |p| self.gpa.free(p);
        self.discovered_workspaces.clearRetainingCapacity();

        var dir = Io.Dir.cwd().openDir(self.io, "workspaces", .{ .iterate = true }) catch return;
        defer dir.close(self.io);

        var it = dir.iterate();
        while (it.next(self.io) catch null) |entry| {
            if (entry.kind == .file and std.mem.endsWith(u8, entry.name, ".dfs")) {
                const full = std.fmt.allocPrint(self.gpa, "workspaces/{s}", .{entry.name}) catch continue;
                self.discovered_workspaces.append(self.gpa, full) catch {
                    self.gpa.free(full);
                };
            }
        }
        std.mem.sort([]u8, self.discovered_workspaces.items, {}, struct {
            fn lessThan(_: void, a: []u8, b: []u8) bool {
                return std.mem.order(u8, a, b) == .lt;
            }
        }.lessThan);
    }

    pub fn showToast(self: *App, msg: []const u8) void {
        if (self.toast_msg) |old| self.gpa.free(old);
        self.toast_msg = self.gpa.dupe(u8, msg) catch null;
        self.toast_ttl = 2.6;
    }

    pub fn showToastFmt(self: *App, comptime fmt: []const u8, args: anytype) void {
        var buf: [256]u8 = undefined;
        const s = std.fmt.bufPrint(&buf, fmt, args) catch return;
        self.showToast(s);
    }

    /// The scene the player is currently in: the host scene, or host + stitched add-ons when a link has arrived.
    fn activeScene(self: *const App) ?*const model.Scene {
        if (self.links.composite) |*c| return &c.scene;
        if (self.scene) |*s| return s;
        return null;
    }

    fn activeCompiled(self: *const App) ?*const eval.CompiledWorkspace {
        if (self.links.composite) |*c| return &c.compiled;
        if (self.compiled) |*c| return c;
        return null;
    }

    pub fn setError(self: *App, msg: []const u8) void {
        if (self.error_msg) |old| self.gpa.free(old);
        self.error_msg = self.gpa.dupe(u8, msg) catch null;
    }

    pub fn clearError(self: *App) void {
        if (self.error_msg) |old| {
            self.gpa.free(old);
            self.error_msg = null;
        }
    }

    pub fn onRealize(self: *App) void {
        // Prefer crisp monospace font for retro-futuristic terminals & UI, with clean fallbacks
        self.font_atlas = FontAtlas.build("JetBrains Mono", 40, 1024) orelse
            FontAtlas.build("Adwaita Mono", 40, 1024) orelse
            FontAtlas.build("monospace", 40, 1024) orelse
            FontAtlas.build("sans-serif", 40, 1024);

        if (self.font_atlas) |*fa| {
            if (!self.renderer.init(fa)) {
                std.debug.print("space: failed to initialize sokol_gfx 3D renderer\n", .{});
                return;
            }
            if (avatar_mod.buildMesh(self.gpa)) |mesh| {
                defer {
                    self.gpa.free(mesh.verts);
                    self.gpa.free(mesh.indices);
                }
                self.avatar_ready = self.renderer.uploadAvatarMesh(mesh.verts, mesh.indices);
            } else |_| {
                self.avatar_ready = false;
            }
            if (avatar_mod.buildCockpit(self.gpa)) |mesh| {
                defer {
                    self.gpa.free(mesh.verts);
                    self.gpa.free(mesh.indices);
                }
                self.cockpit_ready = self.renderer.uploadCockpitMesh(mesh.verts, mesh.indices);
            } else |_| {
                self.cockpit_ready = false;
            }
            self.loadPitCabin();
        }
        self.ui.theme = Theme.fromHostStyle(self.host_style, 1.0);

        if (self.current_path == null) {
            if (self.initial_path) |ip| {
                self.loadSceneFileEx(ip, false);
            } else {
                const default_ws = "workspaces/spaceship.dfs";
                if (Io.Dir.cwd().openFile(self.io, default_ws, .{})) |f| {
                    f.close(self.io);
                    self.loadSceneFileEx(default_ws, false);
                } else |_| if (self.discovered_workspaces.items.len > 0) {
                    self.loadSceneFileEx(self.discovered_workspaces.items[0], false);
                } else {
                    _ = self.loadSceneSource(fallback_dfs, "builtin:fallback.dfs", null, false);
                }
            }
        }
    }

    pub fn onUnrealize(self: *App) void {
        self.renderer.deinit();
    }

    pub fn onStyleChanged(self: *App, st: *const host.HostStyle) void {
        self.host_style = st.*;
        self.ui.theme = Theme.fromHostStyle(st.*, 1.0);
    }

    pub fn requestSceneFile(self: *App, path: []const u8) void {
        self.requestSceneFileEx(path, false);
    }

    pub fn requestSceneFileEx(self: *App, path: []const u8, preserve_camera: bool) void {
        const dup = self.gpa.dupe(u8, path) catch return;
        if (self.pending_load) |old| self.gpa.free(old.path);
        self.pending_load = .{ .path = dup, .preserve_camera = preserve_camera };
        host.df_host_queue_render(self.host_handle);
    }

    fn flushPendingLoad(self: *App) void {
        if (self.pending_load) |req| {
            self.pending_load = null;
            defer self.gpa.free(req.path);
            self.loadSceneFileEx(req.path, req.preserve_camera);
        }
    }

    pub fn loadSceneFileEx(self: *App, path: []const u8, preserve_camera: bool) void {
        var cache_hit = false;
        if (self.loadSceneFileInternal(path, preserve_camera, !preserve_camera, &cache_hit)) {
            if (preserve_camera) {
                self.showToastFmt("Hot-reloaded {s}", .{std.fs.path.basename(path)});
            } else if (self.scene) |*sc| {
                self.showToastFmt("{s} — Drag to look around, Scroll to lean in", .{sc.name});
            }
        }
    }

    fn loadSceneFileInternal(
        self: *App,
        path: []const u8,
        preserve_camera: bool,
        apply_default_camera: bool,
        out_cache_hit: ?*bool,
    ) bool {
        const src = Io.Dir.cwd().readFileAllocOptions(
            self.io,
            path,
            self.gpa,
            .limited(4 * 1024 * 1024),
            .of(u8),
            0,
        ) catch |err| {
            var buf: [512]u8 = undefined;
            const m_err = std.fmt.bufPrint(&buf, "Could not read '{s}': {s}", .{ path, @errorName(err) }) catch "Could not read file";
            self.setError(m_err);
            return false;
        };
        defer self.gpa.free(src);

        const src_hash = SceneCache.hashSource(src);
        if (preserve_camera) {
            self.scene_cache.invalidate(path);
        }

        if (!preserve_camera) {
            if (self.scene_cache.take(path, src_hash)) |cached| {
                var next_scene = cached.scene;
                var next_comp = cached.compiled;
                if (!self.installLoadedWorkspace(&next_scene, &next_comp, src_hash, path, false, apply_default_camera)) {
                    next_comp.deinit();
                    next_scene.deinit();
                    return false;
                }
                if (out_cache_hit) |p| p.* = true;
                self.watcher.watchFile(path);
                return true;
            }
        }

        if (out_cache_hit) |p| p.* = false;
        if (self.loadSceneSourceInternal(src, std.fs.path.basename(path), path, src_hash, preserve_camera, apply_default_camera)) {
            self.watcher.watchFile(path);
            return true;
        }
        return false;
    }

    pub fn loadSceneSource(self: *App, source: [:0]const u8, label: []const u8, path_opt: ?[]const u8, preserve_camera: bool) bool {
        return self.loadSceneSourceInternal(
            source,
            label,
            path_opt,
            SceneCache.hashSource(source),
            preserve_camera,
            !preserve_camera,
        );
    }

    fn loadSceneSourceInternal(
        self: *App,
        source: [:0]const u8,
        label: []const u8,
        path_opt: ?[]const u8,
        src_hash: u64,
        preserve_camera: bool,
        apply_default_camera: bool,
    ) bool {
        var parsed = dfs_parser.parseScene(self.gpa, source, label) catch |err| {
            var buf: [256]u8 = undefined;
            const msg = std.fmt.bufPrint(&buf, "{s}: parser error ({s})", .{ label, @errorName(err) }) catch "Parse error";
            self.setError(msg);
            return false;
        };

        var next_scene = switch (parsed) {
            .ok => |sc| sc,
            .err => |*e| {
                defer e.deinit();
                self.setError(e.diag.message);
                return false;
            },
        };

        var next_comp = eval.compileWorkspace(self.gpa, &next_scene) catch |err| {
            var buf: [256]u8 = undefined;
            const msg = std.fmt.bufPrint(&buf, "{s}: mesh build error ({s})", .{ label, @errorName(err) }) catch "Build error";
            self.setError(msg);
            next_scene.deinit();
            return false;
        };

        if (!self.installLoadedWorkspace(&next_scene, &next_comp, src_hash, path_opt, preserve_camera, apply_default_camera)) {
            next_comp.deinit();
            next_scene.deinit();
            return false;
        }
        return true;
    }

    fn installLoadedWorkspace(
        self: *App,
        next_scene: *model.Scene,
        next_comp: *eval.CompiledWorkspace,
        src_hash: u64,
        path_opt: ?[]const u8,
        preserve_camera: bool,
        apply_default_camera: bool,
    ) bool {
        if (self.host_handle) |hh| {
            if (!host.df_host_make_current(hh)) {
                self.setError("OpenGL 4.3 context is not active");
                return false;
            }
        }

        // Upload new scene buffers to VRAM and immediately free old GPU vertex/index buffers
        if (!self.renderer.uploadWorkspaceMesh(next_comp.vertices, next_comp.indices)) {
            self.setError("Failed to upload workspace vertex/index buffers");
            return false;
        }

        const had_scene = (self.scene != null);
        const switching_files = if (self.current_path) |old_p|
            (if (path_opt) |np| !std.mem.eql(u8, old_p, np) else false)
        else
            false;

        if (!preserve_camera and switching_files and self.scene != null and self.compiled != null) {
            // Shelve previous room in bounded cache (or unload immediately if over limit to save RAM)
            self.scene_cache.shelveOrUnload(
                self.current_path.?,
                self.current_source_hash,
                self.scene.?,
                self.compiled.?,
            );
        } else {
            if (self.compiled) |*old_c| old_c.deinit();
            if (self.scene) |*old_s| old_s.deinit();
        }

        self.scene = next_scene.*;
        self.compiled = next_comp.*;
        self.current_source_hash = src_hash;
        self.hovered_control_idx = null;
        self.active_computer_idx = null;
        self.press_ctrl_idx = null;
        protocol_mod.seedSceneDefaults(&self.scene.?, &self.state) catch {};

        if (path_opt) |p| {
            const dup_p = self.gpa.dupe(u8, p) catch null;
            if (self.current_path) |old_p| self.gpa.free(old_p);
            self.current_path = dup_p;
        }

        if (!preserve_camera) {
            self.scene_time = 0.0;
            if (apply_default_camera) {
                self.camera.setFromSpec(self.scene.?.camera, !had_scene);
            }
            if (self.pointer_locked) {
                _ = host.df_host_set_pointer_lock(self.host_handle, false);
            }
        } else {
            self.camera.home = self.scene.?.camera;
        }

        // Add-on links belong to the scene that declared them: forget the old ones, register the new ones.
        self.links.reset(self.io, &self.scene.?, self.current_path, &self.state);
        self.tiles.reset();
        vehicle_mod.seedEconomy(&self.state);
        bank_mod.seedDefaults(&self.state);
        // Auto-summon distant remotes + space med LOD declared as remotes/addons with auto intent.
        for (self.scene.?.remotes) |rem| {
            if (rem.auto) _ = self.links.summon(rem.name, &self.state);
        }
        // Auto-summon quincy med LOD when entering open space.
        if (self.scene.?.findAddon("quincy_med") != null) {
            _ = self.links.summon("quincy_med", &self.state);
        }
        self.applyWalkBounds();

        self.clearError();
        self.updateWindowTitle();
        return true;
    }

    fn loadSettingsFromState(self: *App) void {
        const view = self.state.getOrDefault("settings_third_person", 0.0);
        self.settings.view = if (view >= 0.5) .third_person else .first_person;
        self.settings.mouse_sens = m.clamp(self.state.getOrDefault("settings_mouse_sens", 1.0), 0.25, 3.0);
        self.settings.invert_y = self.state.getOrDefault("settings_invert_y", 0.0) >= 0.5;
        self.settings.fov_deg = m.clamp(self.state.getOrDefault("settings_fov", 58.0), 40.0, 85.0);
    }

    fn persistSettings(self: *App) void {
        self.state.setEx("settings_third_person", if (self.settings.view == .third_person) 1.0 else 0.0, true) catch {};
        self.state.setEx("settings_mouse_sens", self.settings.mouse_sens, true) catch {};
        self.state.setEx("settings_invert_y", if (self.settings.invert_y) 1.0 else 0.0, true) catch {};
        self.state.setEx("settings_fov", self.settings.fov_deg, true) catch {};
    }

    fn processFuelCommerce(self: *App) void {
        if (self.state.get("fuel_buy_25") >= 0.5) {
            self.state.setEx("fuel_buy_25", 0.0, true) catch {};
            if (vehicle_mod.buyFuelPack(&self.state, 0.25, 35.0)) {
                bank_mod.appendTxn(&self.state, .fuel_25, -35.0);
                self.persistSave();
                self.showToast("Purchased 25% fuel (−35 cr)");
            } else {
                self.showToast("Not enough credits for 25% pack");
            }
        }
        if (self.state.get("fuel_buy_50") >= 0.5) {
            self.state.setEx("fuel_buy_50", 0.0, true) catch {};
            if (vehicle_mod.buyFuelPack(&self.state, 0.50, 60.0)) {
                bank_mod.appendTxn(&self.state, .fuel_50, -60.0);
                self.persistSave();
                self.showToast("Purchased 50% fuel (−60 cr)");
            } else {
                self.showToast("Not enough credits for 50% pack");
            }
        }
        if (self.state.get("fuel_tow") >= 0.5) {
            self.state.setEx("fuel_tow", 0.0, true) catch {};
            if (vehicle_mod.offerTow(&self.state)) {
                bank_mod.appendTxn(&self.state, .tow, -80.0);
                self.persistSave();
                self.showToast("Emergency tow armed — 15% fuel, fly home");
            } else {
                self.showToast("Tow unavailable (already used or fuel remaining)");
            }
        }
    }

    fn forceFirstPerson(self: *const App) bool {
        return self.inSkiff();
    }

    /// Aboard the skiff: first person only, cockpit welded to the hull.
    fn inSkiff(self: *const App) bool {
        return self.camera.cockpit_locked or self.camera.active_mode == .vehicle or self.state.getOrDefault(vehicle_mod.BOARDED_VAR, 0.0) >= 0.5;
    }

    fn loadPitCabin(self: *App) void {
        const path = "workspaces/skiff_cockpit.dfs";
        const src = Io.Dir.cwd().readFileAllocOptions(
            self.io,
            path,
            self.gpa,
            .limited(2 * 1024 * 1024),
            .of(u8),
            0,
        ) catch |err| {
            std.debug.print("space: skiff cockpit not loaded ({s})\n", .{@errorName(err)});
            return;
        };
        defer self.gpa.free(src);
        var parsed = dfs_parser.parseScene(self.gpa, src, path) catch |err| {
            std.debug.print("space: skiff cockpit parse failed ({s})\n", .{@errorName(err)});
            return;
        };
        switch (parsed) {
            .err => |*diag| {
                std.debug.print("space: skiff cockpit: {s}\n", .{diag.owned_msg});
                diag.deinit();
                return;
            },
            .ok => |scene| {
                self.pit_scene = scene;
            },
        }
        const sc = if (self.pit_scene) |*s| s else return;
        var comp = eval.compileWorkspace(self.gpa, sc) catch |err| {
            std.debug.print("space: skiff cockpit compile failed ({s})\n", .{@errorName(err)});
            sc.deinit();
            self.pit_scene = null;
            return;
        };
        if (!self.renderer.uploadPitMesh(comp.vertices, comp.indices)) {
            comp.deinit();
            if (self.pit_scene) |*s| s.deinit();
            self.pit_scene = null;
            return;
        }
        self.pit_compiled = comp;
        self.pit_ready = true;
    }

    /// The cabin mesh that flies with the pilot. On from the moment they sit, so the ship cannot be left behind.
    fn flightCabinActive(self: *const App) bool {
        return self.pit_ready and self.inSkiff();
    }

    fn landingBeacon(self: *const App) m.Vec3 {
        const path = self.current_path orelse "";
        if (std.mem.indexOf(u8, path, "quincy") != null) return m.Vec3.init(0, 10, 140);
        if (std.mem.indexOf(u8, path, "tau9") != null) {
            if (self.camera.hull_fwd.z > 0.25) return m.Vec3.init(0, 12, 140);
            return m.Vec3.init(0, 8, -360);
        }
        return m.Vec3.init(0, 3, -36);
    }

    fn publishSkiffInstruments(self: *App) void {
        if (!self.inSkiff()) return;
        const att = self.camera.attitude();
        const speed = self.camera.airspeed;
        self.state.setRuntime("skiff_speed", speed, true) catch {};
        self.state.setRuntime("skiff_speed_norm", m.clamp(speed / 48.0, 0.0, 1.0), true) catch {};
        self.state.setRuntime("skiff_throttle", self.camera.throttle, true) catch {};
        self.state.setRuntime("skiff_pitch_deg", att.pitch_deg, true) catch {};
        self.state.setRuntime("skiff_roll_deg", att.roll_deg, true) catch {};
        self.state.setRuntime("skiff_yaw_deg", att.yaw_deg, true) catch {};

        const ship = if (self.camera.active_mode == .vehicle) self.camera.fly_ctrl.pos else self.camera.cur_pose.pos;
        const to = self.landingBeacon().sub(ship);
        var fwd = m.Vec3.init(self.camera.hull_fwd.x, 0, self.camera.hull_fwd.z);
        var right = m.Vec3.init(self.camera.hull_right.x, 0, self.camera.hull_right.z);
        if (fwd.lenSq() < 1e-6) fwd = m.Vec3.init(0, 0, -1);
        if (right.lenSq() < 1e-6) right = m.Vec3.init(1, 0, 0);
        fwd = fwd.normalize();
        right = right.normalize();
        const ahead = to.x * fwd.x + to.z * fwd.z;
        const side = to.x * right.x + to.z * right.z;
        const len = @max(@sqrt(ahead * ahead + side * side), 0.001);
        self.state.setRuntime("skiff_beacon_x", m.clamp(side / len, -1.0, 1.0), true) catch {};
        self.state.setRuntime("skiff_beacon_y", m.clamp(ahead / len, -1.0, 1.0), true) catch {};
    }

    fn renderCameraBasis(self: *const App) cam_mod.CameraBasis {
        if (self.camera.active_mode == .vehicle) return self.camera.vehicleBasis();
        const eyes = avatar_mod.renderEye(self.settings, self.camera.cur_pose, self.forceFirstPerson());
        var pose = self.camera.cur_pose;
        pose.pos = eyes.eye;
        pose.target = eyes.target;
        return cam_mod.poseToBasisFar(pose, self.camera.home.far);
    }

    /// Cockpit eye for the boarded skiff in the current (possibly stitched) scene.
    fn skiffCockpitSeat(self: *const App) ?struct { eye: m.Vec3, yaw: f32, pitch: f32 } {
        const sc = self.activeScene() orelse return null;

        if (sc.findControlIdx("board_skiff")) |idx| {
            const hatch = sc.controls[idx];
            var n = hatch.normal;
            if (n.lenSq() < 0.01) n = m.Vec3.init(0, 0, 1);
            n = n.normalize();
            // Sit just inside the hatch, looking toward the hangar mouth (opposite hatch normal).
            // Hatch sits off the centerline. n×up points back toward the canopy center.
            const right = n.cross(m.Vec3.up);
            const eye = hatch.pos.sub(n.scale(0.55)).add(right.scale(0.55)).add(m.Vec3.init(0, -0.07, 0));
            const look = n.scale(-1.0);
            const yaw = std.math.radiansToDegrees(std.math.atan2(-look.x, -look.z));
            return .{ .eye = eye, .yaw = yaw, .pitch = -8.0 };
        }
        if (sc.findControlIdx("board_skiff_quincy")) |idx| {
            const hatch = sc.controls[idx].pos;
            // Parked skiff faces +Z (outbound); seat under canopy slightly aft of hatch.
            return .{
                .eye = m.Vec3.init(hatch.x, 1.22, hatch.z - 0.35),
                .yaw = 180.0,
                .pitch = -6.0,
            };
        }
        if (self.current_path) |path| {
            if (std.mem.indexOf(u8, path, "skiff.dfs") != null) {
                return .{ .eye = m.Vec3.init(0.0, 1.18, 0.35), .yaw = 0.0, .pitch = -6.0 };
            }
        }
        return null;
    }

    fn inCargoAirlock(self: *const App) bool {
        const sc = self.activeScene() orelse return false;
        return sc.findControlIdx("board_skiff") != null;
    }

    fn stepAirlock(self: *App, dt: f32) void {
        if (!self.inCargoAirlock()) return;
        const sealed = self.state.getOrDefault("station_sealed", 0.0) >= 0.5;
        const exterior = self.state.getOrDefault("hangar_doors_open", 0.0) >= 0.5;
        const pressure = self.state.getOrDefault("bay_pressure", 1.0);
        const next = vehicle_mod.stepBayPressure(pressure, sealed, exterior, dt);
        self.state.setRuntime("bay_pressure", next, true) catch {};
        self.state.setRuntime("bay_clear", if (vehicle_mod.bayIsClear(next)) 1.0 else 0.0, true) catch {};
    }

    /// Asymmetric airlock rules the protocol toggle cannot express.
    fn airlockBlocks(self: *App, ctrl_idx: usize) bool {
        const sc = self.activeScene() orelse return false;
        if (ctrl_idx >= sc.controls.len) return false;
        const name = sc.controls[ctrl_idx].name;
        const boarded = self.state.getOrDefault(vehicle_mod.BOARDED_VAR, 0.0) >= 0.5;
        const sealed = self.state.getOrDefault("station_sealed", 0.0) >= 0.5;
        const exterior = self.state.getOrDefault("hangar_doors_open", 0.0) >= 0.5;
        const pressure = self.state.getOrDefault("bay_pressure", 1.0);

        const leaving = std.mem.eql(u8, name, "board_skiff") or std.mem.eql(u8, name, "disembark_skiff") or std.mem.eql(u8, name, "board_skiff_quincy");
        if (leaving and boarded) {
            if (!vehicle_mod.mayDisembark(pressure, sealed, exterior)) {
                self.showToast("Cannot disembark — bay is sealed or depressurized");
                return true;
            }
        }
        if (std.mem.eql(u8, name, "seal_station") and exterior) {
            self.showToast("Close the exterior doors before touching the station bulkhead");
            return true;
        }
        if (std.mem.eql(u8, name, "open_hangar") and !exterior) {
            if (!boarded or !sealed or !vehicle_mod.bayIsClear(pressure)) {
                self.showToast("Seal the station and wait for the bay to depressurize");
                return true;
            }
        }
        return false;
    }

    fn syncSkiffSeating(self: *App) void {
        const boarded = self.state.getOrDefault(vehicle_mod.BOARDED_VAR, 0.0) >= 0.5;
        defer self.prev_boarded = boarded;

        const sealed = self.state.getOrDefault("station_sealed", 0.0) >= 0.5;
        const exterior = self.state.getOrDefault("hangar_doors_open", 0.0) >= 0.5;
        const clear = vehicle_mod.bayIsClear(self.state.getOrDefault("bay_pressure", 1.0));
        const egress = self.inCargoAirlock() and boarded and sealed and exterior and clear;

        if (egress and self.transition == null) {
            if (self.camera.active_mode != .vehicle) {
                if (!self.camera.cockpit_locked) {
                    if (self.skiffCockpitSeat()) |seat| {
                        self.camera.enterCockpit(seat.eye, seat.yaw, seat.pitch);
                    }
                }
                self.camera.setMode(.vehicle);
                if (!self.egress_flight) {
                    self.egress_flight = true;
                    self.showToast("Exterior open — fly out. You stay in the cockpit.");
                }
            }
            return;
        }
        if (!egress) self.egress_flight = false;

        if (self.camera.active_mode == .vehicle) {
            if (self.inCargoAirlock() and boarded) {
                if (self.skiffCockpitSeat()) |seat| {
                    self.camera.enterCockpit(seat.eye, seat.yaw, seat.pitch);
                }
            } else if (self.camera.cockpit_locked) {
                self.camera.cockpit_locked = false;
            }
            return;
        }

        if (boarded and !self.camera.cockpit_locked) {
            if (self.skiffCockpitSeat()) |seat| {
                self.camera.enterCockpit(seat.eye, seat.yaw, seat.pitch);
                if (!self.prev_boarded) {
                    self.showToast("Seated — seal the station doors, then wait for vacuum");
                }
            }
        } else if (!boarded and self.camera.cockpit_locked) {
            self.camera.exitCockpit();
            self.showToast("Disembarked — free to walk");
        }
    }

    /// Crossing the hangar mouth loads Tau-9. The pilot keeps flying from there.
    fn maybeLeaveBay(self: *App) void {
        if (self.transition != null or self.camera.active_mode != .vehicle) return;
        if (!self.egress_flight) return;
        const sc = self.activeScene() orelse return;
        const launch = sc.findControlIdx("launch_to_space") orelse return;
        const hatch_i = sc.findControlIdx("board_skiff") orelse return;
        var n = sc.controls[hatch_i].normal;
        if (n.lenSq() < 0.01) n = m.Vec3.init(0, 0, 1);
        n = n.normalize();
        const along = self.camera.cur_pose.pos.sub(sc.controls[hatch_i].pos).dot(n.scale(-1.0));
        if (along > 8.5) self.beginControlTransition(launch);
    }

    fn clearMovementInputs(self: *App) void {
        self.drag_button = 0;
        self.key_w = false;
        self.key_a = false;
        self.key_s = false;
        self.key_d = false;
        self.key_q = false;
        self.key_e = false;
        self.key_left = false;
        self.key_right = false;
        self.key_up = false;
        self.key_down = false;
        self.key_space = false;
        self.jump_pressed = false;
        self.pending_look_dx = 0;
        self.pending_look_dy = 0;
        self.pending_pan_dx = 0;
        self.pending_pan_dy = 0;
        self.pending_zoom = 0;
    }

    fn probeCoords(self: *const App) struct { x: f32, y: f32 } {
        if (self.pointer_locked) {
            return .{ .x = self.logical_w * 0.5, .y = self.logical_h * 0.5 };
        }
        return .{ .x = self.ui.input.mouse_x, .y = self.ui.input.mouse_y };
    }

    fn isTabletFullView(self: *const App) bool {
        return self.tablet.loaded and self.tablet.expanded;
    }

    fn refreshControlScope(self: *const App) void {
        const p = self.camera.cur_pose.pos;
        const boarded = self.state.getOrDefault(vehicle_mod.BOARDED_VAR, 0.0) >= 0.5;
        transition_mod.active_scope = self.links.scopeAt(p.x, p.z, boarded);
    }

    fn currentHoveredControl(self: *const App) ?usize {
        if (self.transition != null or self.overlay_open or self.show_help_modal or self.active_computer_idx != null or self.isTabletFullView() or (!self.pointer_locked and self.tablet.isControllingOs())) return null;
        self.refreshControlScope();
        const sc = self.activeScene() orelse return null;
        if (sc.controls.len == 0) return null;
        const p = self.probeCoords();
        return transition_mod.findHoveredControl(
            sc.controls,
            self.renderCameraBasis(),
            self.logical_w,
            self.logical_h,
            self.ui.theme.scale,
            p.x,
            p.y,
        );
    }

    fn openComputer(self: *App, comp_idx: usize) void {
        const sc = self.activeScene() orelse return;
        if (comp_idx >= sc.computers.len) return;
        self.active_computer_idx = comp_idx;
        self.press_ctrl_idx = null;
        self.clearMovementInputs();
        if (self.pointer_locked) {
            _ = host.df_host_set_pointer_lock(self.host_handle, false);
        }
        host.df_host_queue_render(self.host_handle);
    }

    fn persistSave(self: *App) void {
        if (self.save_path) |sp| {
            save_mod.saveStateToDisk(self.gpa, self.io, sp, &self.state) catch |err| {
                std.debug.print("space: warning: could not write save '{s}': {s}\n", .{ sp, @errorName(err) });
            };
        }
    }

    fn triggerControlIndex(self: *App, ctrl_idx: usize) void {
        if (self.transition != null) return;
        const sc = self.activeScene() orelse return;
        if (self.airlockBlocks(ctrl_idx)) return;
        const eff = protocol_mod.activateControl(sc, ctrl_idx, &self.state) catch return;
        switch (eff) {
            .none => {},
            .begin_transition => |idx| self.beginControlTransition(idx),
            .summon_link => |idx| self.summonControl(idx),
            .open_computer => |oc| {
                self.openComputer(oc.comp_idx);
                if (oc.toast.len > 0) self.showToast(oc.toast);
            },
            .activated_tech => |at| {
                if (at.state_changed) {
                    audio.beep(if (at.toggled_on) 920.0 else 640.0, 24, 2);
                    const ctrl = sc.controls[ctrl_idx];
                    if (std.mem.eql(u8, ctrl.name, "fuel_hose")) {
                        bank_mod.appendTxn(&self.state, .fuel_hose, 0.0);
                    }
                    self.persistSave();
                }
                if (at.toast.len > 0) self.showToast(at.toast);
                if (at.look_at_ctrl_idx) |li| {
                    if (li < sc.controls.len) {
                        protocol_mod.lookAtWorldPoint(&self.camera, sc.controls[li].pos);
                    }
                }
            },
        }
    }

    fn triggerComputerAction(self: *App, comp_idx: usize, act_idx: usize) void {
        const sc = self.activeScene() orelse return;
        const eff = protocol_mod.executeComputerAction(sc, comp_idx, act_idx, &self.state) catch return;
        if (eff.state_changed) {
            audio.beep(780.0, 22, 2);
            self.persistSave();
        }
        if (eff.toast.len > 0) self.showToast(eff.toast);
        if (eff.look_at_ctrl_idx) |li| {
            if (li < sc.controls.len) {
                protocol_mod.lookAtWorldPoint(&self.camera, sc.controls[li].pos);
            }
        }
        if (eff.close_modal) {
            self.active_computer_idx = null;
        }
    }

    /// A `.summon` control was pressed: start the add-on load stage (or reject / acknowledge it).
    fn summonControl(self: *App, ctrl_idx: usize) void {
        const sc = self.activeScene() orelse return;
        if (ctrl_idx >= sc.controls.len) return;
        const addon_name = sc.controls[ctrl_idx].addon;
        const label = self.links.labelOf(addon_name);
        switch (self.links.summon(addon_name, &self.state)) {
            .unknown => self.showToastFmt("No add-on link '{s}' declared in this scene", .{addon_name}),
            .started => {
                audio.beep(660.0, 36, 2);
                self.showToastFmt("{s} summoned — loading…", .{label});
            },
            .loading => self.showToastFmt("{s} is already on its way", .{label}),
            .ready => {
                if (sc.controls[ctrl_idx].set_var.len > 0) {
                    audio.beep(640.0, 40, 2);
                    self.showToastFmt("{s} • door open", .{label});
                } else self.showToastFmt("{s} is connected — doors open", .{label});
            },
            .resident => {
                audio.beep(880.0, 90, 1);
                self.showToastFmt("{s} • you are here", .{label});
            },
            .offline => {
                // Two low buzzes: this level isn't connected.
                audio.beep(170.0, 150, 0);
                audio.beep(150.0, 210, 0);
                self.showToastFmt("{s} • NOT CONNECTED — level offline", .{label});
            },
        }
    }

    /// Drive add-on link load stages; re-upload the mesh when a link is stitched into the scene.
    fn stepLinks(self: *App, dt: f32) void {
        const sc = &(self.scene orelse return);
        const comp = &(self.compiled orelse return);
        const res = self.links.step(self.io, dt, sc, comp, &self.state);

        if (res.failed_label) |lbl| {
            audio.beep(150.0, 220, 0);
            self.showToastFmt("{s} failed to load", .{lbl});
        }
        if (res.stitched) {
            if (self.activeScene()) |asc| {
                protocol_mod.seedSceneDefaults(asc, &self.state) catch {};
            }
            if (self.activeCompiled()) |ac| {
                var ok = true;
                if (self.host_handle) |hh| ok = host.df_host_make_current(hh);
                if (!ok or !self.renderer.uploadWorkspaceMesh(ac.vertices, ac.indices)) {
                    self.setError("Failed to upload stitched add-on mesh");
                }
            }
            if (res.arrived_label) |lbl| {
                audio.beep(880.0, 110, 1);
                audio.beep(1175.0, 220, 1);
                self.showToastFmt("{s} has arrived — doors open", .{lbl});
            }
        }

        self.applyWalkBounds();
    }

    /// Extra walkable floor = the scene's own `.walkable` rects + floor of stitched add-ons whose doors are open.
    fn applyWalkBounds(self: *App) void {
        var rects: [cam_mod.MAX_EXTRA_BOUNDS]cam_mod.WalkBounds = undefined;
        var n: usize = 0;
        if (self.scene) |*sc| {
            for (sc.walkable) |r| {
                if (n >= rects.len) break;
                rects[n] = .{ .min_x = r.min_x, .max_x = r.max_x, .min_z = r.min_z, .max_z = r.max_z };
                n += 1;
            }
        }
        n += self.links.walkRects(&self.state, rects[n..]);
        self.camera.setExtraBounds(rects[0..n]);
    }

    fn beginControlTransition(self: *App, ctrl_idx: usize) void {
        if (self.transition != null) return;
        const sc = self.activeScene() orelse return;
        if (ctrl_idx >= sc.controls.len) return;
        const ctrl = &sc.controls[ctrl_idx];
        if (ctrl.target_scene.len == 0) return;

        const resolved = scene_cache.resolveScenePath(self.gpa, self.current_path, ctrl.target_scene) catch return;
        defer self.gpa.free(resolved);

        const tr = SceneTransition.start(
            self.gpa,
            ctrl,
            resolved,
            self.camera.cur_pose,
            sc.name,
        ) catch return;

        self.transition = tr;
        self.paused = true;
        self.toast_ttl = 0.0;
        self.clearMovementInputs();
        if (self.pointer_locked) {
            _ = host.df_host_set_pointer_lock(self.host_handle, false);
        }
        host.df_host_queue_render(self.host_handle);
    }

    fn fmtZ(buf: []u8, comptime fmt: []const u8, args: anytype) [*:0]const u8 {
        const s = std.fmt.bufPrint(buf[0 .. buf.len - 1], fmt, args) catch return "Space";
        buf[s.len] = 0;
        return buf[0..s.len :0].ptr;
    }

    fn updateWindowTitle(self: *App) void {
        const sc = &(self.scene orelse return);
        const comp = &(self.compiled orelse return);
        var title_buf: [256]u8 = undefined;
        var sub_buf: [256]u8 = undefined;
        const title_z = fmtZ(&title_buf, "{s}", .{sc.name});
        const sub_z = if (self.current_path) |p|
            fmtZ(&sub_buf, "{s} • {d} tris", .{ std.fs.path.basename(p), comp.triangleCount() })
        else
            fmtZ(&sub_buf, "{d} tris", .{comp.triangleCount()});
        host.df_host_set_title(self.host_handle, title_z, sub_z);
    }

    fn setOverlayOpen(self: *App, open: bool) void {
        self.overlay_open = open;
        if (!open) self.settings_page = false;
        host.df_host_set_menu_active(self.host_handle, open);
        if (open) {
            if (self.pointer_locked) {
                _ = host.df_host_set_pointer_lock(self.host_handle, false);
            }
            self.scanWorkspaces();
        }
    }

    fn triggerGlanceIndex(self: *App, idx: usize) void {
        if (self.inSkiff()) return;
        if (self.scene) |*sc| {
            if (idx < sc.glances.len) {
                const g = sc.glances[idx];
                self.camera.applyGlance(g.yaw_deg, g.pitch_deg, g.lean);
                self.showToastFmt("Glance: {s}", .{g.name});
                return;
            }
        }
        const defaults = [_]struct { n: []const u8, y: f32, p: f32, l: f32 }{
            .{ .n = "Main Desk", .y = 0.0, .p = -8.0, .l = 0.0 },
            .{ .n = "Left Shelves & Scope", .y = 44.0, .p = -3.0, .l = 0.08 },
            .{ .n = "Bot Companion & Dock", .y = -46.0, .p = -9.0, .l = 0.08 },
            .{ .n = "Space Viewport", .y = 26.0, .p = 12.0, .l = 0.12 },
            .{ .n = "Overhead Hutch", .y = 0.0, .p = 15.0, .l = 0.10 },
        };
        if (idx < defaults.len) {
            const d = defaults[idx];
            self.camera.applyGlance(d.y, d.p, d.l);
            self.showToastFmt("Glance: {s}", .{d.n});
        }
    }

    pub fn onEvent(self: *App, ev: *const host.Event) void {
        switch (ev.getKind()) {
            .menu_toggle => {
                self.setOverlayOpen(ev.key != 0);
            },
            .fullscreen_changed => {},
            .pointer_lock_changed => {
                self.pointer_locked = (ev.key != 0);
                if (self.pointer_locked) {
                    self.ui.input.mouse_x = -1000;
                    self.ui.input.mouse_y = -1000;
                    self.tablet.clearPointer();
                }
            },
            .rel_mouse_move => {
                if (self.pointer_locked) {
                    self.pending_look_dx += @floatCast(ev.x);
                    self.pending_look_dy += @floatCast(ev.y);
                }
            },
            .mouse_move => {
                const mx: f32 = @floatCast(ev.x);
                const my: f32 = @floatCast(ev.y);
                if (!self.pointer_locked) {
                    self.ui.input.mouse_x = mx;
                    self.ui.input.mouse_y = my;
                }
                if (self.press_ctrl_idx != null and !self.pointer_locked) {
                    if (std.math.hypot(mx - self.press_x, my - self.press_y) > 8.0) {
                        self.press_ctrl_idx = null;
                        self.drag_button = 1;
                        self.last_drag_x = mx;
                        self.last_drag_y = my;
                    }
                }
                if (self.drag_button != 0 and !self.pointer_locked) {
                    const dx = mx - self.last_drag_x;
                    const dy = my - self.last_drag_y;
                    self.last_drag_x = mx;
                    self.last_drag_y = my;
                    if (self.drag_button == 1) {
                        self.pending_look_dx += dx;
                        self.pending_look_dy += dy;
                    } else if (self.drag_button == 2 or self.drag_button == 3) {
                        self.pending_pan_dx += dx;
                        self.pending_pan_dy += dy;
                    }
                }
            },
            .pointer_leave => {
                if (!self.pointer_locked) {
                    self.ui.input.mouse_x = -1000;
                    self.ui.input.mouse_y = -1000;
                }
            },
            .mouse_down => {
                const mx: f32 = @floatCast(ev.x);
                const my: f32 = @floatCast(ev.y);
                if (!self.pointer_locked) {
                    self.ui.input.mouse_x = mx;
                    self.ui.input.mouse_y = my;
                    if (ev.key == 1) {
                        self.ui.input.mouse_down = true;
                        self.ui.input.mouse_pressed = true;
                    }
                } else if (ev.key == 1) {
                    if (self.currentHoveredControl()) |cidx| {
                        self.triggerControlIndex(cidx);
                        return;
                    }
                }
                if (ev.key == 1 and !self.ui.wants_mouse and !self.pointer_locked and !self.show_help_modal and self.active_computer_idx == null and !self.overlay_open and !self.isTabletFullView()) {
                    if (self.currentHoveredControl()) |cidx| {
                        self.press_ctrl_idx = cidx;
                        self.press_x = mx;
                        self.press_y = my;
                    }
                }
                if (!self.ui.wants_mouse and !self.show_help_modal and self.active_computer_idx == null and !self.isTabletFullView() and self.press_ctrl_idx == null) {
                    self.drag_button = ev.key;
                    self.last_drag_x = mx;
                    self.last_drag_y = my;
                }
            },
            .mouse_up => {
                if (ev.key == 1) {
                    self.ui.input.mouse_down = false;
                    self.ui.input.mouse_released = true;
                    if (self.press_ctrl_idx) |cidx| {
                        self.press_ctrl_idx = null;
                        if (self.currentHoveredControl()) |cur| {
                            if (cur == cidx) {
                                self.triggerControlIndex(cidx);
                            }
                        }
                    }
                }
                if (self.drag_button == ev.key) {
                    self.drag_button = 0;
                }
            },
            .scroll => {
                const dy: f32 = @floatCast(ev.y);
                if (!self.ui.wants_mouse and !self.isTabletFullView()) {
                    self.pending_zoom += dy;
                }
            },
            .key_down => {
                const key = ev.getKey();
                const ctrl = (ev.mods & host.Mod.ctrl) != 0;
                self.key_shift = (ev.mods & host.Mod.shift) != 0;

                if (ctrl and key == .q) {
                    host.df_host_quit(self.host_handle);
                    return;
                }
                if (self.transition != null) {
                    return;
                }
                if (ctrl and key == .o) {
                    host.df_host_open_file_dialog(self.host_handle);
                    return;
                }

                if (self.isTabletFullView()) {
                    if (self.pointer_locked and key == .escape) {
                        _ = host.df_host_set_pointer_lock(self.host_handle, false);
                        return;
                    }
                    _ = self.tablet.handleKeyDown(key, ev.key, ev.unicode);
                    return;
                }

                if (self.active_computer_idx) |comp_idx| {
                    switch (key) {
                        .escape => self.active_computer_idx = null,
                        .k1, .k2, .k3, .k4, .k5, .k6, .k7, .k8, .k9 => {
                            const ai: usize = @intCast(@backingInt(key) - @backingInt(host.Key.k1));
                            self.triggerComputerAction(comp_idx, ai);
                        },
                        .enter, .space => {
                            if (self.activeScene()) |sc| {
                                if (comp_idx < sc.computers.len and sc.computers[comp_idx].actions.len > 0) {
                                    const acts = sc.computers[comp_idx].actions;
                                    var chosen: usize = 0;
                                    for (acts, 0..) |*a, idx| {
                                        const ok = self.state.isSatisfied(a.requires);
                                        const done = (a.set_var.len > 0 and a.toggle_var.len == 0 and self.state.get(a.set_var) >= 0.5);
                                        if (ok and !done) {
                                            chosen = idx;
                                            break;
                                        }
                                    }
                                    self.triggerComputerAction(comp_idx, chosen);
                                }
                            }
                        },
                        else => {},
                    }
                    return;
                }

                switch (key) {
                    .escape => {
                        if (self.pointer_locked) {
                            _ = host.df_host_set_pointer_lock(self.host_handle, false);
                        } else if (self.show_help_modal) {
                            self.show_help_modal = false;
                        } else if (self.overlay_open) {
                            self.setOverlayOpen(false);
                        } else {
                            self.paused = !self.paused;
                            self.showToast(if (self.paused) "Paused" else "Resumed");
                        }
                    },
                    .f1, .slash => self.show_help_modal = !self.show_help_modal,
                    .f3 => self.show_perf_hud = !self.show_perf_hud,
                    .h => self.show_hud_bar = !self.show_hud_bar,
                    .g => self.guide_collapsed = !self.guide_collapsed,
                    .t => {
                        const now_on = self.tablet.toggleLoaded();
                        self.showToast(if (now_on) "Floating Tablet Loaded" else "Floating Tablet Dismissed");
                    },
                    .enter => {
                        if (self.currentHoveredControl()) |cidx| {
                            self.triggerControlIndex(cidx);
                        }
                    },
                    .space => {
                        if (self.currentHoveredControl()) |cidx| {
                            self.triggerControlIndex(cidx);
                        } else {
                            self.key_space = true;
                            self.jump_pressed = true;
                        }
                    },
                    .tab => {
                        if (self.inSkiff()) {
                            self.showToast("In the skiff — first person only. Disembark to change camera");
                        } else {
                            if (self.pointer_locked) _ = host.df_host_set_pointer_lock(self.host_handle, false);
                            self.camera.cycleMode();
                            self.showToastFmt("Camera: {s}", .{self.camera.modeName()});
                        }
                    },
                    .f => {
                        if (self.inSkiff()) {
                            self.showToast("In the skiff — look around; the cockpit stays with the ship");
                        } else {
                            const grounded = self.camera.primaryGroundedMode();
                            self.camera.setMode(if (self.camera.active_mode == .fly) grounded else .fly);
                            self.showToastFmt("Camera: {s}", .{self.camera.modeName()});
                        }
                    },
                    .o, .k6 => {
                        if (self.inSkiff()) {
                            self.showToast("In the skiff — first person only");
                        } else {
                            const grounded = self.camera.primaryGroundedMode();
                            self.camera.setMode(if (self.camera.active_mode == .orbit) grounded else .orbit);
                            self.showToastFmt("Camera: {s}", .{self.camera.modeName()});
                        }
                    },
                    .l => {
                        const want = !self.pointer_locked;
                        if (host.df_host_set_pointer_lock(self.host_handle, want)) {
                            self.showToast("Pointer locked — move mouse to look around (Esc to release)");
                        } else if (!want) {
                            self.showToast("Pointer unlocked");
                        } else if (host.df_host_is_cursor_force_visible(self.host_handle)) {
                            self.showToast("Cursor shown for 30s after Esc");
                        }
                    },
                    .r, .home => {
                        if (self.camera.cockpit_locked) {
                            if (self.skiffCockpitSeat()) |seat| {
                                self.camera.enterCockpit(seat.eye, seat.yaw, seat.pitch);
                            }
                            self.showToast("Reset skiff seat view");
                        } else {
                            self.camera.resetHome();
                            self.showToast("Returned to Home Anchor");
                        }
                    },
                    .k1 => self.triggerGlanceIndex(0),
                    .k2 => self.triggerGlanceIndex(1),
                    .k3 => self.triggerGlanceIndex(2),
                    .k4 => self.triggerGlanceIndex(3),
                    .k5 => self.triggerGlanceIndex(4),
                    .w => self.key_w = true,
                    .a => self.key_a = true,
                    .s => self.key_s = true,
                    .d => self.key_d = true,
                    .q => self.key_q = true,
                    .e => self.key_e = true,
                    .left => self.key_left = true,
                    .right => self.key_right = true,
                    .up => self.key_up = true,
                    .down => self.key_down = true,
                    else => {},
                }
            },
            .key_up => {
                const key = ev.getKey();
                self.key_shift = (ev.mods & host.Mod.shift) != 0;
                switch (key) {
                    .w => self.key_w = false,
                    .a => self.key_a = false,
                    .s => self.key_s = false,
                    .d => self.key_d = false,
                    .q => self.key_q = false,
                    .e => self.key_e = false,
                    .left => self.key_left = false,
                    .right => self.key_right = false,
                    .up => self.key_up = false,
                    .down => self.key_down = false,
                    .space => self.key_space = false,
                    else => {},
                }
            },
            else => {},
        }
    }

    pub fn onRender(self: *App, info: *const host.FrameInfo) void {
        self.fb_w = @max(info.fb_width, 1);
        self.fb_h = @max(info.fb_height, 1);
        self.logical_w = @max(info.logical_width, 1);
        self.logical_h = @max(info.logical_height, 1);

        const now_sec = if (info.frame_time_sec > 0) info.frame_time_sec else gpu.df_time_sec();
        var dt: f32 = if (self.last_frame_sec > 0 and now_sec > self.last_frame_sec)
            @floatCast(now_sec - self.last_frame_sec)
        else
            0.016;
        self.last_frame_sec = now_sec;
        const raw_frame_ms = dt * 1000.0;
        dt = m.clamp(dt, 0.0005, 0.1);
        self.last_dt = dt;

        self.flushPendingLoad();

        if (self.transition == null and self.watcher.poll(now_sec)) {
            if (self.current_path) |cp| {
                const copy = self.gpa.dupe(u8, cp) catch null;
                if (copy) |c| {
                    defer self.gpa.free(c);
                    self.loadSceneFileEx(c, true);
                }
            }
        }

        self.ui_time += dt;
        self.state.step(dt);
        if (self.transition == null) self.stepLinks(dt);
        if (!self.paused) {
            if (self.activeScene()) |active_sc| protocol_mod.stepSimulations(active_sc, &self.state, dt) catch {};
            self.scene_time += dt;
            // In-game hours: 1 real second ≈ 0.05 in-game hours (~3 min/orbit wall-clock for 10.7h).
            self.world_time_h += dt * (0.05);
            if (self.activeScene()) |asc| {
                remote_mod.publishOrbit(&self.state, self.world_time_h, asc.remotes, asc.environment.planet_dir);
                if (asc.tile_grid) |grid| {
                    self.tiles.update(self.io, &self.links, &self.state, grid, self.current_path, self.camera.cur_pose.pos);
                }
            }
            self.processFuelCommerce();
        }
        if (self.toast_ttl > 0) {
            self.toast_ttl = @max(0, self.toast_ttl - dt);
        }

        // Gamepad + keyboard + pointer camera input
        var gp = host.GamepadState{};
        host.df_gamepad_poll(&gp);

        if (self.transition) |*tr| {
            const outcome = tr.step(dt, &self.camera, &self.render_cfg.scene_brightness);
            switch (outcome) {
                .keep_playing => {},
                .ready_to_load => {
                    var cache_hit = false;
                    const load_path = self.gpa.dupe(u8, tr.target_path) catch null;
                    if (load_path) |lp| {
                        defer self.gpa.free(lp);
                        if (self.loadSceneFileInternal(lp, false, false, &cache_hit)) {
                            tr.onSceneLoaded(
                                &self.scene.?,
                                &self.camera,
                                cache_hit,
                                self.scene_cache.count(),
                            );
                        } else {
                            tr.deinit();
                            self.transition = null;
                            self.render_cfg.scene_brightness = 1.0;
                            self.paused = false;
                        }
                    }
                },
                .finished => {
                    tr.deinit();
                    self.transition = null;
                    self.render_cfg.scene_brightness = 1.0;
                    self.paused = false;
                    if (self.scene) |*sc| {
                        self.showToastFmt("Entered {s}", .{sc.name});
                    }
                },
            }
            self.pending_look_dx = 0;
            self.pending_look_dy = 0;
            self.pending_pan_dx = 0;
            self.pending_pan_dy = 0;
            self.pending_zoom = 0;
        } else {
            self.render_cfg.scene_brightness = 1.0;
            self.stepAirlock(dt);
            self.syncSkiffSeating();
            self.maybeLeaveBay();

            if (gp.connected and (gp.buttons_pressed & host.GamepadBtn.a) != 0) {
                if (self.currentHoveredControl()) |cidx| {
                    self.triggerControlIndex(cidx);
                }
            }

            if (self.transition == null and self.active_computer_idx == null and !self.isTabletFullView()) {
                var move_fwd: f32 = (if (self.key_w) @as(f32, 1) else 0) - (if (self.key_s) @as(f32, 1) else 0);
                var move_right: f32 = (if (self.key_d) @as(f32, 1) else 0) - (if (self.key_a) @as(f32, 1) else 0);
                var move_up: f32 = (if (self.key_e) @as(f32, 1) else 0) - (if (self.key_q) @as(f32, 1) else 0);

                const key_look_rate: f32 = 420.0 * dt;
                var look_dx = self.pending_look_dx + ((if (self.key_right) @as(f32, 1) else 0) - (if (self.key_left) @as(f32, 1) else 0)) * key_look_rate;
                var look_dy = self.pending_look_dy + ((if (self.key_down) @as(f32, 1) else 0) - (if (self.key_up) @as(f32, 1) else 0)) * key_look_rate;

                if (gp.connected) {
                    if (@abs(gp.ly) > 0.14) move_fwd -= gp.ly;
                    if (@abs(gp.lx) > 0.14) move_right += gp.lx;
                    move_up += gp.rt - gp.lt;
                    if (@abs(gp.rx) > 0.14) look_dx += gp.rx * 520.0 * dt;
                    if (@abs(gp.ry) > 0.14) look_dy += gp.ry * 520.0 * dt;
                }

                const flying = self.camera.active_mode == .fly or self.camera.active_mode == .vehicle;
                const walking = self.camera.active_mode == .walk or self.camera.active_mode == .seated;
                var cin = CameraInput{
                    .move_fwd = m.clamp(move_fwd, -1, 1),
                    .move_right = m.clamp(move_right, -1, 1),
                    .move_up = m.clamp(move_up, -1, 1),
                    .boost = self.key_shift or (flying and self.key_space),
                    .jump = walking and self.jump_pressed,
                    .look_dx = look_dx,
                    .look_dy = look_dy,
                    .pan_dx = self.pending_pan_dx,
                    .pan_dy = self.pending_pan_dy,
                    .zoom_delta = self.pending_zoom,
                    .viewport_h = self.logical_h,
                    .fly_speed = if (self.camera.active_mode == .vehicle) 22.0 else 2.6,
                };
                self.jump_pressed = false;
                self.settings.applyToInput(&cin);
                if (self.camera.active_mode == .vehicle) {
                    // Stick (pitch / roll) is free. Throttle is what burns fuel and makes speed.
                    const fuel = vehicle_mod.burnFuel(&self.state, self.camera.throttle * (if (cin.boost) @as(f32, 1.15) else 0.7), dt);
                    if (fuel <= 0.001) {
                        cin.fly_speed = 0;
                        cin.boost = false;
                    }
                }
                self.camera.update(&cin, dt);
            }

            self.pending_look_dx = 0;
            self.pending_look_dy = 0;
            self.pending_pan_dx = 0;
            self.pending_pan_dy = 0;
            self.pending_zoom = 0;
        }

        const gms: f32 = @floatCast(self.renderer.lastGpuMs());
        self.perf.push(raw_frame_ms, gms);

        self.publishSkiffInstruments();
        // World copy of the cabin collapses while the flying shell is drawn, so the two don't stack.
        const follower = self.flightCabinActive();
        self.state.setRuntime("skiff_cabin_hide", if (follower) 0.0 else 1.0, true) catch {};
        const cam_basis = self.renderCameraBasis();
        if (self.activeScene()) |asc| {
            if (self.activeCompiled()) |acomp| {
                const atlas_ptr: ?*const FontAtlas = if (self.font_atlas) |*fa| fa else null;
                self.frame_state.evaluateWithState(asc, acomp, atlas_ptr, cam_basis, self.scene_time, &self.state) catch {};
            }
        }

        self.buildUi();
        self.tablet.step(dt);
        if (self.tablet.syncBank(&self.state, &self.bank_session)) {
            self.persistSave();
        }
        self.renderer.setUiImage(
            @intCast(tablet_mod.eink.WIDTH),
            @intCast(tablet_mod.eink.HEIGHT),
            self.tablet.rgbaFrame(),
        );

        const default_env = model.Environment{};
        const env_ptr = if (self.activeScene()) |sc| &sc.environment else &default_env;

        const embarked = self.forceFirstPerson();
        self.render_cfg.avatar = if (self.avatar_ready and avatar_mod.shouldDrawAvatar(self.settings, embarked))
            .{
                .world = avatar_mod.worldMatrix(self.camera.cur_pose),
                .mats = avatar_mod.suitMaterials(),
            }
        else
            null;
        const pit_anchor = if (self.camera.cockpit_locked)
            self.camera.seated_ctrl.seat_anchor
        else
            self.camera.fly_ctrl.pos;
        self.render_cfg.pit_nodes = &.{};
        self.render_cfg.pit_mats = &.{};
        if (follower) {
            if (self.pit_scene) |*psc| {
                if (self.pit_compiled) |*pcomp| {
                    self.state.setRuntime("skiff_cabin_hide", 1.0, true) catch {};
                    const atlas_ptr: ?*const FontAtlas = if (self.font_atlas) |*fa| fa else null;
                    self.pit_frame.evaluateWithState(psc, pcomp, atlas_ptr, cam_basis, self.scene_time, &self.state) catch {};
                    const eye = if (self.camera.active_mode == .vehicle)
                        self.camera.fly_ctrl.pos
                    else if (self.camera.cockpit_locked)
                        self.camera.seated_ctrl.seat_anchor
                    else
                        self.camera.cur_pose.pos;
                    const mount = avatar_mod.cockpitMount(
                        eye,
                        self.camera.hull_right,
                        self.camera.hull_up,
                        self.camera.hull_fwd,
                    );
                    for (self.pit_frame.node_gpus.items) |*node| {
                        const local = m.Mat4{ .cols = .{ node.col0, node.col1, node.col2, node.col3 } };
                        node.* = eval.NodeGpu.fromMat4(mount.mul(local));
                    }
                    for (self.pit_frame.world_quads.items) |quad| {
                        if (self.frame_state.world_quads.items.len >= 16000) break;
                        self.frame_state.world_quads.append(self.gpa, transformQuad(quad, mount)) catch break;
                    }
                    self.render_cfg.pit_nodes = self.pit_frame.node_gpus.items;
                    self.render_cfg.pit_mats = self.pit_frame.mat_gpus.items;
                }
            }
        }
        // The stitched cabin (or the flying copy) is the cockpit. The box frame is only a fallback.
        self.render_cfg.cockpit = if (self.cockpit_ready and embarked and !self.pit_ready)
            .{
                .world = avatar_mod.cockpitMatrix(pit_anchor, self.camera.hull_right, self.camera.hull_up, self.camera.hull_fwd),
                .mats = avatar_mod.cockpitMaterials(),
            }
        else
            null;

        self.renderer.render(
            info.gl_fbo,
            self.fb_w,
            self.fb_h,
            self.logical_w,
            self.logical_h,
            cam_basis,
            env_ptr,
            &self.frame_state,
            self.render_cfg,
            self.scene_time,
            self.ui.dl.prims.items,
        );
    }

    fn shortGlanceLabel(buf: []u8, num: usize, full: []const u8) []const u8 {
        var end: usize = @min(full.len, 9);
        for (0..end) |i| {
            if (full[i] == '&' or full[i] == '/') {
                end = i;
                break;
            }
        }
        const trimmed = std.mem.trim(u8, full[0..end], " ");
        return std.fmt.bufPrint(buf, "{d} {s}", .{ num, trimmed }) catch "View";
    }

    fn buildUi(self: *App) void {
        const atlas = &(self.font_atlas orelse return);
        self.ui.beginFrame(self.logical_w, self.logical_h);
        const margin = self.ui.theme.px(14);

        // Floating 3D Door / Computer / Tech Controls (when not in transition or modal overlay)
        if (self.transition == null and !self.overlay_open and !self.show_help_modal and self.active_computer_idx == null and !self.isTabletFullView()) {
            self.refreshControlScope();
            if (self.activeScene()) |sc| {
                if (sc.controls.len > 0) {
                    const p = self.probeCoords();
                    const proto_target = protocol_mod.activeProtocolControlIdx(sc, &self.state);
                    self.hovered_control_idx = transition_mod.drawFloatingControlsEx(
                        &self.ui,
                        atlas,
                        sc.controls,
                        self.camera.basis(),
                        p.x,
                        p.y,
                        self.pointer_locked,
                        self.ui_time,
                        &self.state,
                        proto_target,
                    );
                } else {
                    self.hovered_control_idx = null;
                }
            }
        } else {
            self.hovered_control_idx = null;
        }

        // Error banner if .dfs has a syntax/semantic error on hot-reload
        var guide_top_y = margin;
        if (self.error_msg) |emsg| {
            const er = Rect{ .x = margin, .y = margin, .w = @min(self.logical_w - margin * 2, self.ui.theme.px(680)), .h = self.ui.theme.px(52) };
            self.ui.dl.roundedRect(er, self.ui.theme.danger_bg, self.ui.theme.px(10), self.ui.theme.danger, 1.5, 12.0);
            self.ui.dl.textInRect(atlas, er.inset(self.ui.theme.px(12)), self.ui.theme.px(11.5), emsg, self.ui.theme.text, .left);
            guide_top_y = er.y + er.h + self.ui.theme.px(8);
        }

        // Top-left Live Room Protocol & Simple Tech Instructions Guide (toggle with G)
        if (!self.overlay_open and self.transition == null and self.active_computer_idx == null and !self.isTabletFullView() and !self.show_help_modal and self.show_hud_bar) {
            if (self.activeScene()) |sc| {
                const gres = protocol_mod.drawGuideHud(
                    &self.ui,
                    atlas,
                    sc,
                    &self.state,
                    margin,
                    guide_top_y,
                    self.guide_collapsed,
                );
                if (gres.toggle_collapsed) {
                    self.guide_collapsed = !self.guide_collapsed;
                }
                if (gres.look_at_ctrl_idx) |li| {
                    if (li < sc.controls.len) {
                        protocol_mod.lookAtWorldPoint(&self.camera, sc.controls[li].pos);
                        self.showToastFmt("Facing: {s}", .{sc.controls[li].label});
                    }
                }
                if (gres.open_comp_idx) |ci| {
                    self.openComputer(ci);
                }
            }
        }

        // Left Workspace Drawer (Esc / menu button) — or Settings page
        if (self.overlay_open and self.transition == null) {
            const sw = self.ui.theme.px(320);
            const sh = @max(self.logical_h - margin * 2 - self.ui.theme.px(58), self.ui.theme.px(260));
            const sheet = Rect{ .x = margin, .y = margin, .w = sw, .h = sh };
            self.ui.panel(sheet, self.ui.theme.px(12), false);

            var y = sheet.y + self.ui.theme.px(14);
            const x = sheet.x + self.ui.theme.px(14);
            const w = sheet.w - self.ui.theme.px(28);

            if (self.settings_page) {
                self.ui.dl.text(atlas, x, y, self.ui.theme.px(12.5), "SETTINGS", self.ui.theme.accent);
                y += self.ui.theme.px(28);
                self.ui.dl.text(atlas, x, y, self.ui.theme.px(11), "CAMERA VIEW", self.ui.theme.text_muted);
                y += self.ui.theme.px(18);
                const vw = (w - self.ui.theme.px(8)) * 0.5;
                if (self.ui.button(atlas, "view_1st", .{ .x = x, .y = y, .w = vw, .h = self.ui.theme.px(30) }, "First Person", self.settings.view == .first_person)) {
                    self.settings.view = .first_person;
                    self.persistSettings();
                }
                if (self.ui.button(atlas, "view_3rd", .{ .x = x + vw + self.ui.theme.px(8), .y = y, .w = vw, .h = self.ui.theme.px(30) }, "Third Person", self.settings.view == .third_person and !self.inSkiff())) {
                    if (self.inSkiff()) {
                        self.showToast("The skiff is first person only");
                    } else self.settings.view = .third_person;
                    self.persistSettings();
                }
                y += self.ui.theme.px(42);
                self.ui.dl.text(atlas, x, y, self.ui.theme.px(11), "MOUSE SENSITIVITY", self.ui.theme.text_muted);
                y += self.ui.theme.px(18);
                const sw3 = (w - self.ui.theme.px(16)) / 3.0;
                if (self.ui.button(atlas, "sens_lo", .{ .x = x, .y = y, .w = sw3, .h = self.ui.theme.px(28) }, "0.7x", self.settings.mouse_sens < 0.85)) {
                    self.settings.mouse_sens = 0.7;
                    self.persistSettings();
                }
                if (self.ui.button(atlas, "sens_mid", .{ .x = x + sw3 + self.ui.theme.px(8), .y = y, .w = sw3, .h = self.ui.theme.px(28) }, "1.0x", self.settings.mouse_sens >= 0.85 and self.settings.mouse_sens < 1.4)) {
                    self.settings.mouse_sens = 1.0;
                    self.persistSettings();
                }
                if (self.ui.button(atlas, "sens_hi", .{ .x = x + (sw3 + self.ui.theme.px(8)) * 2, .y = y, .w = sw3, .h = self.ui.theme.px(28) }, "1.6x", self.settings.mouse_sens >= 1.4)) {
                    self.settings.mouse_sens = 1.6;
                    self.persistSettings();
                }
                y += self.ui.theme.px(40);
                if (self.ui.button(atlas, "invert_y", .{ .x = x, .y = y, .w = w, .h = self.ui.theme.px(30) }, if (self.settings.invert_y) "Invert Y • ON" else "Invert Y • OFF", self.settings.invert_y)) {
                    self.settings.invert_y = !self.settings.invert_y;
                    self.persistSettings();
                }
                y += self.ui.theme.px(42);
                self.ui.dl.text(atlas, x, y, self.ui.theme.px(11), "DISPLAY", self.ui.theme.text_muted);
                y += self.ui.theme.px(18);
                const is_fs = host.df_host_is_fullscreen(self.host_handle);
                if (self.ui.button(atlas, "toggle_fullscreen", .{ .x = x, .y = y, .w = w, .h = self.ui.theme.px(30) }, if (is_fs) "Fullscreen • ON (F11)" else "Fullscreen • OFF (F11)", is_fs)) {
                    host.df_host_toggle_fullscreen(self.host_handle);
                }
                y = sheet.y + sheet.h - self.ui.theme.px(50);
                if (self.ui.button(atlas, "settings_back", .{ .x = x, .y = y, .w = w, .h = self.ui.theme.px(32) }, "← Back to Workspaces", false)) {
                    self.settings_page = false;
                }
            } else {
                self.ui.dl.text(atlas, x, y, self.ui.theme.px(12.5), "WORKSPACES", self.ui.theme.accent);
                y += self.ui.theme.px(24);

                if (self.ui.button(atlas, "open_file", .{ .x = x, .y = y, .w = w, .h = self.ui.theme.px(32) }, "Open Workspace File… (Ctrl+O)", false)) {
                    host.df_host_open_file_dialog(self.host_handle);
                }
                y += self.ui.theme.px(38);
                if (self.ui.button(atlas, "open_settings", .{ .x = x, .y = y, .w = w, .h = self.ui.theme.px(30) }, "Settings…", false)) {
                    self.settings_page = true;
                }
                y += self.ui.theme.px(36);

                for (self.discovered_workspaces.items, 0..) |wp, idx| {
                    if (y + self.ui.theme.px(36) > sheet.y + sheet.h - self.ui.theme.px(120)) break;
                    const active = if (self.current_path) |cp| std.mem.endsWith(u8, cp, std.fs.path.basename(wp)) else false;
                    var id_buf: [32]u8 = undefined;
                    const id_s = std.fmt.bufPrint(&id_buf, "ws_{d}", .{idx}) catch "ws";
                    if (self.ui.button(atlas, id_s, .{ .x = x, .y = y, .w = w, .h = self.ui.theme.px(32) }, std.fs.path.basename(wp), active)) {
                        self.requestSceneFileEx(wp, false);
                        self.setOverlayOpen(false);
                    }
                    y += self.ui.theme.px(38);
                }

                y = sheet.y + sheet.h - self.ui.theme.px(116);
                const tab_drawer_lbl = if (self.tablet.loaded) "Dismiss Floating Tablet (T)" else "Load Floating Tablet (T)";
                if (self.ui.button(atlas, "drawer_tablet", .{ .x = x, .y = y, .w = w, .h = self.ui.theme.px(30) }, tab_drawer_lbl, self.tablet.loaded)) {
                    _ = self.tablet.toggleLoaded();
                    self.setOverlayOpen(false);
                }

                y = sheet.y + sheet.h - self.ui.theme.px(74);
                self.ui.dl.text(atlas, x, y, self.ui.theme.px(11), "CAMERA MODE", self.ui.theme.text_muted);
                y += self.ui.theme.px(18);
                if (self.inSkiff()) {
                    self.ui.dl.text(atlas, x, y, self.ui.theme.px(12), "Skiff cockpit — first person", self.ui.theme.accent);
                } else {
                    const bw = (w - self.ui.theme.px(12)) / 3.0;
                    const grounded = self.camera.primaryGroundedMode();
                    if (self.ui.button(atlas, "cm_seat", .{ .x = x, .y = y, .w = bw, .h = self.ui.theme.px(30) }, grounded.label(), self.camera.active_mode.isGrounded())) {
                        self.camera.setMode(grounded);
                    }
                    if (self.ui.button(atlas, "cm_fly", .{ .x = x + bw + self.ui.theme.px(6), .y = y, .w = bw, .h = self.ui.theme.px(30) }, "Roam", self.camera.active_mode == .fly)) {
                        self.camera.setMode(.fly);
                    }
                    if (self.ui.button(atlas, "cm_orb", .{ .x = x + (bw + self.ui.theme.px(6)) * 2, .y = y, .w = bw, .h = self.ui.theme.px(30) }, "Orbit", self.camera.active_mode == .orbit)) {
                        self.camera.setMode(.orbit);
                    }
                }
            }
        }

        // Fuel / credits HUD while boarded or in vehicle / space
        if (self.transition == null and (self.camera.active_mode == .vehicle or self.state.get(vehicle_mod.BOARDED_VAR) >= 0.5)) {
            const fuel = self.state.getOrDefault(vehicle_mod.FUEL_VAR, vehicle_mod.START_FUEL);
            const credits = self.state.getOrDefault(vehicle_mod.CREDITS_VAR, vehicle_mod.START_CREDITS);
            var fuel_buf: [64]u8 = undefined;
            const fuel_s = std.fmt.bufPrint(&fuel_buf, "FUEL {d:.0}%   CR {d:.0}", .{ fuel * 100.0, credits }) catch "FUEL";
            const hud = Rect{ .x = self.logical_w - margin - self.ui.theme.px(200), .y = margin, .w = self.ui.theme.px(190), .h = self.ui.theme.px(34) };
            self.ui.panel(hud, self.ui.theme.px(8), true);
            const col = if (fuel < vehicle_mod.LOW_FUEL) self.ui.theme.danger else self.ui.theme.text;
            self.ui.dl.text(atlas, hud.x + self.ui.theme.px(10), hud.y + self.ui.theme.px(9), self.ui.theme.px(12), fuel_s, col);
        }

        // Performance HUD (F3)
        if (self.show_perf_hud) {
            const tris = if (self.activeCompiled()) |c| c.triangleCount() else 0;
            perf_hud.drawPerfHud(
                &self.ui,
                atlas,
                &self.perf,
                self.fb_w,
                self.fb_h,
                self.renderer.active_samples,
                tris,
                self.frame_state.world_quads.items.len,
                margin,
            );
        }

        // Compact Bottom Workstation Bar (toggle with H, hidden during cinematic transition)
        if (self.show_hud_bar and self.transition == null and !self.isTabletFullView()) {
            const bar_h = self.ui.theme.px(40);
            const bar_w = @min(self.logical_w - margin * 2, self.ui.theme.px(960));
            const bar = Rect{
                .x = (self.logical_w - bar_w) * 0.5,
                .y = self.logical_h - margin - bar_h,
                .w = bar_w,
                .h = bar_h,
            };
            self.ui.panel(bar, self.ui.theme.px(20), true);

            var bx = bar.x + self.ui.theme.px(10);
            const by = bar.y + self.ui.theme.px(6);
            const bh = bar_h - self.ui.theme.px(12);

            // Mode button
            var mode_lbl_buf: [32]u8 = undefined;
            const mode_lbl = std.fmt.bufPrint(&mode_lbl_buf, "{s} (Tab)", .{self.camera.modeName()}) catch "Seated";
            const mw = self.ui.theme.px(110);
            if (self.ui.button(atlas, "hud_mode", .{ .x = bx, .y = by, .w = mw, .h = bh }, mode_lbl, true)) {
                self.camera.cycleMode();
            }
            bx += mw + self.ui.theme.px(8);

            // Quick Glance station buttons (1..5), dynamically labeled from active scene!
            const fallback_labels = [_][]const u8{ "Desk", "Shelves", "Bot Bay", "Window", "Door" };
            const n_glances: usize = if (self.scene) |*sc| @min(@max(sc.glances.len, 0), 5) else 5;
            const count = if (n_glances > 0) n_glances else 5;
            const gw = self.ui.theme.px(84);
            for (0..count) |gi| {
                if (bx + gw > bar.x + bar.w - self.ui.theme.px(270)) break;
                var lbl_buf: [32]u8 = undefined;
                const raw_name = if (self.scene != null and gi < self.scene.?.glances.len)
                    self.scene.?.glances[gi].name
                else
                    fallback_labels[gi];
                const sl = shortGlanceLabel(&lbl_buf, gi + 1, raw_name);
                var gid_buf: [16]u8 = undefined;
                const gid = std.fmt.bufPrint(&gid_buf, "gl_{d}", .{gi}) catch "gl";
                if (self.ui.button(atlas, gid, .{ .x = bx, .y = by, .w = gw, .h = bh }, sl, false)) {
                    self.triggerGlanceIndex(gi);
                }
                bx += gw + self.ui.theme.px(5);
            }

            // Right side Tablet Load/Dismiss, Guide toggle, GPU ms readout + Help button
            const help_w = self.ui.theme.px(32);
            const help_r = Rect{ .x = bar.x + bar.w - self.ui.theme.px(10) - help_w, .y = by, .w = help_w, .h = bh };
            if (self.ui.button(atlas, "hud_help", help_r, "?", self.show_help_modal)) {
                self.show_help_modal = !self.show_help_modal;
            }

            const guide_w = self.ui.theme.px(74);
            const guide_r = Rect{ .x = help_r.x - self.ui.theme.px(6) - guide_w, .y = by, .w = guide_w, .h = bh };
            if (self.ui.button(atlas, "hud_guide", guide_r, "Guide (G)", !self.guide_collapsed)) {
                self.guide_collapsed = !self.guide_collapsed;
            }

            const tab_w = self.ui.theme.px(92);
            const tab_r = Rect{ .x = guide_r.x - self.ui.theme.px(6) - tab_w, .y = by, .w = tab_w, .h = bh };
            const tab_lbl = if (self.tablet.loaded) "Tablet (T)" else "Load Pad (T)";
            if (self.ui.button(atlas, "hud_tablet", tab_r, tab_lbl, self.tablet.loaded)) {
                const now_on = self.tablet.toggleLoaded();
                self.showToast(if (now_on) "Floating Tablet Loaded" else "Floating Tablet Dismissed");
            }

            var stat_buf: [64]u8 = undefined;
            const avg_g = self.perf.avgGpuMs();
            const stat_s = std.fmt.bufPrint(&stat_buf, "GPU {d:.2}ms", .{avg_g}) catch "";
            const stat_r = Rect{ .x = bx, .y = bar.y, .w = tab_r.x - bx - self.ui.theme.px(8), .h = bar.h };
            if (stat_r.w > self.ui.theme.px(56)) {
                self.ui.dl.textInRect(atlas, stat_r, self.ui.theme.px(11), stat_s, self.ui.theme.text_muted, .right);
            }
        }

        // Floating E-Ink Tablet & Full Tablet View (AeriesOS Light Edition VM)
        if (!self.pointer_locked and self.transition == null and self.active_computer_idx == null and !self.show_help_modal) {
            switch (self.tablet.drawUi(&self.ui, atlas, self.ui_time)) {
                .none => {},
                .entered_full_view => {
                    self.clearMovementInputs();
                    if (self.pointer_locked) {
                        _ = host.df_host_set_pointer_lock(self.host_handle, false);
                    }
                    self.showToast("AeriesOS Light Edition — Full Tablet View");
                },
                .exited_full_view => {},
                .dismissed => self.showToast("Floating Tablet Dismissed (Press T or Load Pad to restore)"),
                .powered_off => self.showToast("Tablet Powered Off"),
                .powered_on => self.showToast("Powering On AeriesOS Light Edition…"),
                .rebooted => self.showToast("Rebooting AeriesOS Light Edition VM…"),
                .volume_changed => {},
            }
        } else {
            self.tablet.clearPointer();
            if (self.pointer_locked and self.transition == null and self.active_computer_idx == null and !self.show_help_modal) {
                // Still render floating slate visually when pointer-locked, without capturing OS pointer
                _ = self.tablet.drawUi(&self.ui, atlas, self.ui_time);
                self.tablet.clearPointer();
            }
        }

        // Interactive Room Computer Terminal Modal
        if (self.active_computer_idx) |cidx| {
            if (self.transition == null) {
                if (self.activeScene()) |sc| {
                    if (cidx < sc.computers.len) {
                        const cres = protocol_mod.drawComputerModal(
                            &self.ui,
                            atlas,
                            &sc.computers[cidx],
                            &self.state,
                            self.ui_time,
                        );
                        if (cres.triggered_action_idx) |ai| {
                            self.triggerComputerAction(cidx, ai);
                        } else if (cres.close) {
                            self.active_computer_idx = null;
                        }
                    } else {
                        self.active_computer_idx = null;
                    }
                }
            }
        }

        // Fixed Transition / Airlock Cutscene & Loading Overlay
        if (self.transition) |*tr| {
            tr.drawOverlay(&self.ui, atlas);
            tr.markLoadingFrameRendered();
        }

        // Add-on link load stage (e.g. the lift car travelling to you): live progress pill
        if (self.transition == null and !self.overlay_open) {
            if (self.links.loadingInfo()) |li| self.drawLinkLoadingPill(atlas, li, margin);
        }

        // Toast notification
        if (self.toast_ttl > 0 and self.transition == null) {
            if (self.toast_msg) |tmsg| {
                const alpha = m.clamp(self.toast_ttl * 2.0, 0.0, 1.0);
                const tw = atlas.measureWidth(tmsg, self.ui.theme.px(12)) + self.ui.theme.px(28);
                const th = self.ui.theme.px(34);
                const tr = Rect{
                    .x = (self.logical_w - tw) * 0.5,
                    .y = margin,
                    .w = tw,
                    .h = th,
                };
                self.ui.dl.roundedRect(tr, self.ui.theme.surface_hud.withAlpha(0.90 * alpha), self.ui.theme.px(17), self.ui.theme.border.withAlpha(0.18 * alpha), 1.0, 10.0);
                self.ui.dl.textInRect(atlas, tr, self.ui.theme.px(12), tmsg, self.ui.theme.text.withAlpha(alpha), .center);
            }
        }

        // Help Modal (F1 / ?)
        if (self.show_help_modal and self.transition == null and self.active_computer_idx == null) {
            const mw = self.ui.theme.px(476);
            const mh = self.ui.theme.px(368);
            const mr = Rect{ .x = (self.logical_w - mw) * 0.5, .y = (self.logical_h - mh) * 0.5, .w = mw, .h = mh };
            self.ui.panel(mr, self.ui.theme.px(14), false);

            var hy = mr.y + self.ui.theme.px(16);
            const hx = mr.x + self.ui.theme.px(20);
            self.ui.dl.text(atlas, hx, hy, self.ui.theme.px(13.5), "SPACE WORKSTATION CONTROLS", self.ui.theme.accent);
            hy += self.ui.theme.px(26);

            const help_rows = [_][2][]const u8{
                .{ "Space / Click Station", "Pull lamp chain, use computer, or enter door" },
                .{ "1 – 4 (in Computer)", "Run terminal command  •  Esc to step away" },
                .{ "G  •  T", "Toggle Room Guide  •  Load/Dismiss Floating Tablet" },
                .{ "Left Drag / Arrows", "Look around 360°" },
                .{ "Scroll Wheel", "Lean in to read screens / Zoom" },
                .{ "1 – 5", "Quick-glance room stations & doors" },
                .{ "6 / O  •  Tab / F", "Orbit camera  •  Cycle Walk / Roam / Orbit" },
                .{ "W A S D + Q E", "Walk floor / Scoot in chair (Shift sprint)" },
                .{ "Space", "Jump (walk)  •  Boost (fly / skiff)" },
                .{ "In the skiff", "W/S pitch, A/D roll, E/Q throttle. Mouse looks. The nose is the flight path." },
                .{ "L  •  R / Home", "Pointer lock  •  Return to anchor" },
                .{ "Esc  •  F3", "Pause / Resume  •  Perf HUD" },
            };
            for (help_rows) |row| {
                self.ui.dl.text(atlas, hx, hy, self.ui.theme.px(11.2), row[0], self.ui.theme.text);
                self.ui.dl.text(atlas, hx + self.ui.theme.px(172), hy, self.ui.theme.px(11.2), row[1], self.ui.theme.text_muted);
                hy += self.ui.theme.px(22);
            }
        }

        self.drawInGameCursor();
        self.ui.endFrame();
    }

    fn linkPhaseText(phase: addon_mod.Phase) []const u8 {
        return switch (phase) {
            .read => "LOCATING",
            .parse => "LINKING SCENE",
            .compile => "BUILDING GEOMETRY",
            .travel => "EN ROUTE",
        };
    }

    fn drawLinkLoadingPill(self: *App, atlas: *const FontAtlas, li: addon_mod.LoadingInfo, margin: f32) void {
        const t = &self.ui.theme;
        const pw = @min(t.px(360), self.logical_w - margin * 2.0);
        const ph = t.px(48);
        const r = Rect{
            .x = (self.logical_w - pw) * 0.5,
            .y = margin + t.px(44),
            .w = pw,
            .h = ph,
        };
        const cyan = m.Vec4.init(0.30, 0.86, 0.98, 1.0);
        self.ui.dl.roundedRect(r, t.surface_hud.withAlpha(0.93), t.px(12), cyan.withAlpha(0.55), 1.2, 14.0);

        var title_buf: [128]u8 = undefined;
        const title = std.fmt.bufPrint(&title_buf, "{s}  •  {s}", .{ li.label, linkPhaseText(li.phase) }) catch li.label;
        self.ui.dl.text(atlas, r.x + t.px(14), r.y + t.px(9), t.px(11.2), title, t.text);

        var pct_buf: [16]u8 = undefined;
        const pct = std.fmt.bufPrint(&pct_buf, "{d}%", .{@as(u32, @intFromFloat(@round(m.clamp(li.progress, 0, 1) * 100.0)))}) catch "";
        const pct_w = atlas.measureWidth(pct, t.px(11.2));
        self.ui.dl.text(atlas, r.x + r.w - t.px(14) - pct_w, r.y + t.px(9), t.px(11.2), pct, cyan);

        const track = Rect{ .x = r.x + t.px(14), .y = r.y + r.h - t.px(15), .w = r.w - t.px(28), .h = t.px(5) };
        self.ui.dl.roundedRect(track, m.Vec4.init(0.0, 0.0, 0.0, 0.45), t.px(2.5), m.Vec4{}, 0, 0);
        const fill_w = track.w * m.clamp(li.progress, 0.0, 1.0);
        if (fill_w > 1.0) {
            self.ui.dl.roundedRect(.{ .x = track.x, .y = track.y, .w = fill_w, .h = track.h }, cyan.withAlpha(0.95), t.px(2.5), m.Vec4{}, 0, 0);
        }
    }

    fn drawInGameCursor(self: *App) void {
        // When hovering the powered-on tablet display, the cursor controls the tablet
        // and AeriesOS renders its own real E-Ink cursor directly on the tablet screen.
        if (!self.pointer_locked and self.tablet.isControllingOs()) {
            return;
        }

        const coords = self.probeCoords();
        if (!self.pointer_locked and (coords.x < 0.0 or coords.y < 0.0 or coords.x > self.logical_w or coords.y > self.logical_h)) {
            return;
        }

        const want_hover: f32 = if (self.hovered_control_idx != null or self.ui.hot_id != 0) 1.0 else 0.0;
        const want_press: f32 = if (self.ui.input.mouse_down or self.drag_button != 0) 1.0 else 0.0;
        const rate = m.clamp(self.last_dt * 14.0, 0.0, 1.0);
        self.cursor_hover_anim = m.lerp(self.cursor_hover_anim, want_hover, rate);
        self.cursor_press_anim = m.lerp(self.cursor_press_anim, want_press, rate);

        const pulse = 0.5 + 0.5 * @sin(self.ui_time * 3.2);
        const core_r = self.ui.theme.px(m.lerp(2.5, 2.0, self.cursor_press_anim) + 0.35 * self.cursor_hover_anim);
        const glow_r = self.ui.theme.px(m.lerp(15.5, 20.0, self.cursor_hover_anim) + 1.4 * pulse - 2.0 * self.cursor_press_anim);

        const glow_col = self.ui.theme.accent.withAlpha(0.95);
        const core_col = m.Vec4.init(1.0, 0.98, 0.92, 1.0);

        self.ui.dl.attentionPoint(
            coords.x,
            coords.y,
            core_r,
            glow_r,
            glow_col,
            core_col,
            self.cursor_hover_anim,
            self.cursor_press_anim,
        );
    }
};

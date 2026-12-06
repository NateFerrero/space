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
const AvatarDraw = @import("render/renderer.zig").AvatarDraw;
const Camera = @import("camera.zig").Camera;
const CameraInput = @import("camera.zig").CameraInput;
const FontAtlas = @import("ui/font.zig").FontAtlas;
const Theme = @import("ui/theme.zig").Theme;
const UiCtx = @import("ui/core.zig").UiCtx;
const Rect = @import("ui/draw.zig").Rect;
const DrawList = @import("ui/draw.zig").DrawList;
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
const fuel_drone_mod = @import("fuel_drone.zig");
const spaceport_mod = @import("spaceport.zig");
const bank_mod = @import("bank.zig");
const jobs_mod = @import("jobs.zig");
const avatar_mod = @import("avatar.zig");
const cam_mod = @import("camera.zig");
const save_mod = @import("save.zig");
const inventory_mod = @import("inventory.zig");

/// True orbital offset of Quincy's Trading Post relative to DEEP-89 Cargo Bay 02 in `tau9_space.dfs` (~538m).
pub const QUINCY_SPACE_POS = m.Vec3.init(135.0, -22.0, -520.0);

const SkiffCheckpoint = enum(u8) {
    none = 0,
    deep89_cargo = 1,
    quincy_ground = 2,
};

const SkiffGroundImpact = struct {
    pos: m.Vec3,
    floor_y: f32,
};

fn quincyDomeU(rel: m.Vec3) f32 {
    // Coupled freeport canopy: Main City Dome (center x = +40, R = 325 x 118 x 228)
    // + Eastern Industrial Spaceport Dome (center x = +420, enlarged to cover
    // the complete lower heavy spaceport and its east-rim docks).
    const u1x = (rel.x - 40.0) / 325.0;
    const u1y = (rel.y + 4.0) / 118.0;
    const u1z = rel.z / 228.0;
    const dome_a = @sqrt(u1x * u1x + u1y * u1y + u1z * u1z);

    const u2x = (rel.x - 420.0) / 360.0;
    const u2y = (rel.y - 12.0) / 150.0;
    const u2z = rel.z / 300.0;
    const dome_b = @sqrt(u2x * u2x + u2y * u2y + u2z * u2z);
    return @min(dome_a, dome_b);
}

fn quincyDomeNormal(rel: m.Vec3) m.Vec3 {
    const u1x = (rel.x - 40.0) / 325.0;
    const u1y = (rel.y + 4.0) / 118.0;
    const u1z = rel.z / 228.0;
    const d1 = u1x * u1x + u1y * u1y + u1z * u1z;

    const u2x = (rel.x - 420.0) / 360.0;
    const u2y = (rel.y - 12.0) / 150.0;
    const u2z = rel.z / 300.0;
    const d2 = u2x * u2x + u2y * u2y + u2z * u2z;

    const g = if (d1 <= d2)
        m.Vec3.init((rel.x - 40.0) / (325.0 * 325.0), (rel.y + 4.0) / (118.0 * 118.0), rel.z / (228.0 * 228.0))
    else
        m.Vec3.init((rel.x - 420.0) / (360.0 * 360.0), (rel.y - 12.0) / (150.0 * 150.0), rel.z / (300.0 * 300.0));
    return if (g.lenSq() < 1e-8) m.Vec3.up else g.normalize();
}

/// Transform a point from `bulkhead.dfs` (where `cargo_bay02` is at `(3.24, 0, 0), rot = (0, -90, 0)`) into Cargo Bay / Tau-9 Space frame.
fn bulkheadToSpacePoint(p: m.Vec3) m.Vec3 {
    return m.Vec3.init(p.z, p.y, 3.24 - p.x);
}

fn bulkheadToSpaceDir(d: m.Vec3) m.Vec3 {
    return m.Vec3.init(d.z, d.y, -d.x);
}

fn spaceToBulkheadPoint(p: m.Vec3) m.Vec3 {
    return m.Vec3.init(3.24 - p.z, p.y, p.x);
}

fn spaceToBulkheadDir(d: m.Vec3) m.Vec3 {
    return m.Vec3.init(-d.z, d.y, d.x);
}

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

const CabinRestKind = enum {
    toilet_sit,
    bed_sit,
    bed_lie,
};

const BackupCamOverride = enum {
    auto,
    force_on,
    force_off,
};

const CabinRestPose = struct {
    kind: CabinRestKind,
    body_pose: avatar_mod.BodyPose,
    feet: m.Vec3,
    body_yaw_deg: f32,
    eye: m.Vec3,
    eye_yaw_deg: f32,
    eye_pitch_deg: f32,
};

pub const App = struct {
    gpa: Allocator,
    io: Io,
    host_handle: ?*host.Host = null,

    renderer: Renderer = .{},
    render_cfg: RenderConfig = .{},
    watcher: FileWatcher,
    inv_watcher: FileWatcher,
    inventory: inventory_mod.Inventory,
    inventory_open: bool = false,
    place_mode: bool = false,
    place_yaw_deg: f32 = 0.0,
    place_tilt_deg: f32 = 0.0,
    place_target: inventory_mod.PlacementTarget = .{},
    place_anim: inventory_mod.PlacementAnim = .{},
    press_place_click: bool = false,
    hovered_item: ?inventory_mod.HoveredItem = null,
    press_item_idx: ?usize = null,
    rmb_down: bool = false,
    rmb_dragged: bool = false,
    rmb_press_x: f32 = 0,
    rmb_press_y: f32 = 0,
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
    lift_deck_a_pending: bool = false,
    lift_deck_a_queued: bool = false,
    tiles: tiles_mod.TileStreamer,
    settings: avatar_mod.Settings = .{},
    settings_page: bool = false,
    avatar_ready: bool = false,
    rest_pose: ?CabinRestPose = null,
    saved_rest_controller: ?cam_mod.SeatedController = null,
    saved_rest_mode: ?cam_mod.CameraMode = null,
    cockpit_ready: bool = false,
    /// Compiled skiff cabin, drawn around the pilot once they fly clear of the berth.
    pit_scene: ?model.Scene = null,
    pit_compiled: ?eval.CompiledWorkspace = null,
    pit_frame: eval.FrameState = undefined,
    pit_ready: bool = false,
    dread_scene: ?model.Scene = null,
    dread_compiled: ?eval.CompiledWorkspace = null,
    dread_ready: bool = false,
    drone_scene: ?model.Scene = null,
    drone_compiled: ?eval.CompiledWorkspace = null,
    drone_frame: eval.FrameState = undefined,
    drone_ready: bool = false,
    fuel_drone: fuel_drone_mod.FuelDroneCutscene = .{},
    spaceport: spaceport_mod.SpaceportState = .{},
    subway: spaceport_mod.SubwayState = .{},
    backup_cam_override: BackupCamOverride = .auto,
    backup_sonar_timer: f32 = 0.0,
    backup_sonar_pulse: f32 = 0.0,
    subway_dyn_rects: [6]cam_mod.WalkBounds = undefined,
    subway_dyn_count: usize = 0,
    live_controls: std.ArrayList(model.ControlDef) = .empty,
    /// True once the exterior is open and the pilot is flying the skiff.
    egress_flight: bool = false,
    /// True once the skiff has cleared Cargo Bay 02's hangar mouth into open space.
    has_left_bay: bool = false,
    /// One-shot reminder when approaching Quincy's plasma shield without clearance.
    shield_warned: bool = false,
    /// One toast per tether, so a connected umbilical does not spam the HUD.
    fuel_tether_warned: bool = false,
    /// Edge-detect boarding so we snap into / out of the cockpit seat once.
    prev_boarded: bool = false,
    autopilot_active: bool = false,
    autopilot_target: ?m.Vec3 = null,
    autopilot_station: bool = false,
    landed_skiff_pos: ?m.Vec3 = null,
    landed_skiff_floor_y: f32 = 0.0,
    landed_skiff_yaw_deg: f32 = 0.0,
    skiff_checkpoint: SkiffCheckpoint = .none,
    skiff_checkpoint_pos: m.Vec3 = m.Vec3.zero,
    skiff_checkpoint_yaw: f32 = -90.0,
    skiff_checkpoint_fuel: f32 = vehicle_mod.START_FUEL,
    skiff_damage: f32 = 0.0,
    skiff_ground_bounce_active: bool = false,
    skiff_bounce_floor_y: f32 = 0.0,
    crash_active: bool = false,
    crash_timer: f32 = 0.0,
    crash_duration: f32 = 0.0,
    crash_explosion_energy: f32 = 0.0,
    train_death_active: bool = false,
    train_death_timer: f32 = 0.0,
    train_death_duration: f32 = 5.0,
    train_death_speed: f32 = 0.0,
    train_death_line: spaceport_mod.RidingCar = .none,
    train_death_last_sec: u32 = 5,
    avatar_walk_phase: f32 = 0.0,
    avatar_walk_amount: f32 = 0.0,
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
    key_strafe_up: bool = false,
    key_strafe_down: bool = false,
    key_strafe_left: bool = false,
    key_strafe_right: bool = false,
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
            .inv_watcher = FileWatcher.init(gpa),
            .inventory = inventory_mod.Inventory.init(gpa),
            .ui = UiCtx.init(gpa),
            .tablet = tab,
            .frame_state = eval.FrameState.init(gpa),
            .pit_frame = eval.FrameState.init(gpa),
            .drone_frame = eval.FrameState.init(gpa),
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
            app.inventory.configureSavePath(sp) catch {};
            _ = app.inventory.loadFromDisk(io) catch |err| blk: {
                std.debug.print("space: warning: could not load inventory for '{s}': {s}\n", .{ sp, @errorName(err) });
                break :blk false;
            };
            if (app.inventory.inv_path) |ip| {
                app.inv_watcher.watchFile(ip);
            }
        }
        vehicle_mod.seedEconomy(&app.state);
        bank_mod.seedDefaults(&app.state);
        jobs_mod.seedDefaults(&app.state);
        const checkpoint_kind = app.state.getOrDefault(vehicle_mod.CHECKPOINT_KIND_VAR, 0.0);
        if (checkpoint_kind >= 1.0 and checkpoint_kind <= 2.0) {
            app.skiff_checkpoint = @enumFromInt(@as(u8, @intFromFloat(checkpoint_kind)));
            app.skiff_checkpoint_pos = m.Vec3.init(
                app.state.getOrDefault(vehicle_mod.CHECKPOINT_X_VAR, 0.0),
                app.state.getOrDefault(vehicle_mod.CHECKPOINT_Y_VAR, 0.0),
                app.state.getOrDefault(vehicle_mod.CHECKPOINT_Z_VAR, 0.0),
            );
            app.skiff_checkpoint_yaw = app.state.getOrDefault(vehicle_mod.CHECKPOINT_YAW_VAR, -90.0);
            app.skiff_checkpoint_fuel = m.clamp(app.state.getOrDefault(vehicle_mod.CHECKPOINT_FUEL_VAR, vehicle_mod.START_FUEL), 0.0, 1.0);
        }
        app.loadSettingsFromState();
        app.scanWorkspaces();
        return app;
    }

    pub fn deinit(self: *App) void {
        if (self.inventory.dirty) self.persistInventory();
        audio.setThrusters(0.0, 0.0);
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
        self.inv_watcher.deinit();
        self.inventory.deinit();
        if (self.font_atlas) |*fa| fa.deinit();
        self.scene_cache.deinit();
        self.links.deinit();
        if (self.compiled) |*c| c.deinit();
        if (self.scene) |*s| s.deinit();
        if (self.pit_compiled) |*c| c.deinit();
        if (self.pit_scene) |*s| s.deinit();
        if (self.dread_compiled) |*c| c.deinit();
        if (self.dread_scene) |*s| s.deinit();
        if (self.drone_compiled) |*c| c.deinit();
        if (self.drone_scene) |*s| s.deinit();
        self.pit_frame.deinit();
        self.drone_frame.deinit();
        self.live_controls.deinit(self.gpa);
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

    fn playerBodyPose(self: *const App) avatar_mod.BodyPose {
        if (self.rest_pose) |rest| return rest.body_pose;
        return if (self.camera.active_mode == .walk) .standing else .sitting;
    }

    fn playerBodyWorld(self: *const App) m.Mat4 {
        if (self.rest_pose) |rest| {
            return avatar_mod.worldMatrixForBody(rest.feet, rest.body_yaw_deg, rest.body_pose, 0.0, 0.0);
        }
        const ctrl = &self.camera.seated_ctrl;
        const feet_y = if (self.camera.active_mode == .walk)
            ctrl.seat_anchor.y - cam_mod.PLAYER_EYE_HEIGHT + ctrl.scoot_offset.y
        else
            ctrl.floor_y;
        const feet = m.Vec3.init(
            ctrl.seat_anchor.x + ctrl.scoot_offset.x,
            feet_y,
            ctrl.seat_anchor.z + ctrl.scoot_offset.z,
        );
        const yaw_deg = std.math.radiansToDegrees(ctrl.yaw);
        const walk = if (self.camera.active_mode == .walk) self.avatar_walk_amount else 0.0;
        return avatar_mod.worldMatrixForBody(feet, yaw_deg, self.playerBodyPose(), self.avatar_walk_phase, walk);
    }

    fn playerAvatarDraw(self: *const App, style: avatar_mod.DrawStyle) AvatarDraw {
        const body_pose = self.playerBodyPose();
        return .{
            .world = self.playerBodyWorld(),
            .mats = avatar_mod.suitMaterials(body_pose, style),
        };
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
            self.loadDreadCabin();
            self.loadDroneMesh();
            self.syncInventoryMesh();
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
        if (!preserve_camera and self.rest_pose != null) self.leaveCabinRestPose();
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
        if (!preserve_camera and self.fuel_drone.active) {
            self.finishFuelDroneDelivery(true);
        }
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
        if (switching_files or !preserve_camera) {
            self.subway.resetRiding();
            self.train_death_active = false;
            self.train_death_timer = 0.0;
            self.train_death_line = .none;
            self.place_mode = false;
            self.place_anim.active = false;
            self.press_place_click = false;
        }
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
                if (self.pointer_locked) {
                    _ = host.df_host_set_pointer_lock(self.host_handle, false);
                }
            }
        } else {
            self.camera.home = self.scene.?.camera;
        }

        // Add-on links belong to the scene that declared them: forget the old ones, register the new ones.
        self.lift_deck_a_pending = false;
        self.lift_deck_a_queued = false;
        self.links.reset(self.io, &self.scene.?, self.current_path, &self.state);
        self.tiles.reset();
        vehicle_mod.seedEconomy(&self.state);
        bank_mod.seedDefaults(&self.state);
        jobs_mod.seedDefaults(&self.state);
        // Auto-summon distant remotes + space med LOD declared as remotes/addons with auto intent.
        for (self.scene.?.remotes) |rem| {
            if (rem.auto) _ = self.links.summon(rem.name, &self.state);
        }
        // Auto-summon quincy med LOD when entering open space.
        if (self.scene.?.findAddon("quincy_med") != null) {
            _ = self.links.summon("quincy_med", &self.state);
        }
        self.applyWalkBounds();
        self.recordMapVisit();

        self.clearError();
        self.updateWindowTitle();
        return true;
    }

    fn mapIdForPath(path_opt: ?[]const u8) tablet_mod.map_ui_mod.MapId {
        const p = path_opt orelse return .deck_b;
        const base = std.fs.path.basename(p);
        if (std.mem.eql(u8, base, "deck_a.dfs")) return .deck_a;
        if (std.mem.eql(u8, base, "bridge_spine.dfs") or
            std.mem.eql(u8, base, "command_bridge.dfs") or
            std.mem.eql(u8, base, "astro_chart_lounge.dfs")) return .deck_c;
        if (std.mem.eql(u8, base, "tau9_space.dfs")) return .tau9;
        if (std.mem.eql(u8, base, "quincy_hub.dfs") or std.mem.startsWith(u8, base, "quincy-")) return .quincy;
        return .deck_b;
    }

    fn recordMapVisit(self: *App) void {
        self.state.seedDefault("map_ship_loc", 0.0) catch {};
        self.state.seedDefault("map_vis_deck_b", 1.0) catch {};
        const mid = mapIdForPath(self.current_path);
        if (mid == .quincy) self.state.seedDefault("qtp_route", 1.0) catch {};
        const vis_key: []const u8 = switch (mid) {
            .deck_a => "map_vis_deck_a",
            .deck_b => "map_vis_deck_b",
            .deck_c => "map_vis_deck_c",
            .tau9 => "map_vis_tau9",
            .quincy => "map_vis_quincy",
        };
        self.state.setEx(vis_key, 1.0, true) catch {};

        switch (mid) {
            .tau9 => self.state.setEx("map_ship_loc", 1.0, true) catch {},
            .quincy => self.state.setEx("map_ship_loc", 2.0, true) catch {},
            .deck_b => {
                // Returning from Tau-9 space docks the skiff back in Cargo Bay 02.
                if (self.state.get("map_ship_loc") >= 0.5 and self.state.get("map_ship_loc") < 1.5) {
                    self.state.setEx("map_ship_loc", 0.0, true) catch {};
                }
            },
            else => {},
        }
    }

    fn buildMapSnapshot(self: *const App) tablet_mod.map_ui_mod.MapSnapshot {
        const MapUiMod = tablet_mod.map_ui_mod;
        var snap = MapUiMod.MapSnapshot{};

        var mask: u8 = MapUiMod.MapId.deck_b.bit();
        if (self.state.get("map_vis_deck_a") >= 0.5 or self.links.stageOf("deck_a") == .ready) mask |= MapUiMod.MapId.deck_a.bit();
        if (self.state.get("map_vis_deck_c") >= 0.5) mask |= MapUiMod.MapId.deck_c.bit();
        if (self.state.get("map_vis_tau9") >= 0.5) mask |= MapUiMod.MapId.tau9.bit();
        if (self.state.get("map_vis_quincy") >= 0.5) mask |= MapUiMod.MapId.quincy.bit();

        const raw_ship = self.state.get("map_ship_loc");
        snap.ship_loc = if (raw_ship >= 1.5) .quincy else if (raw_ship >= 0.5) .tau9 else .deck_b;
        switch (snap.ship_loc) {
            .deck_b => {
                snap.ship_x = 8.64;
                snap.ship_z = 0.0;
            },
            .tau9 => {
                snap.ship_x = self.camera.cur_pose.pos.x;
                snap.ship_z = self.camera.cur_pose.pos.z;
            },
            .quincy => {
                snap.ship_x = 0.0;
                snap.ship_z = 14.0;
            },
        }

        const p = self.camera.cur_pose.pos;
        snap.player_yaw_deg = self.camera.cur_pose.yaw;
        const base = if (self.current_path) |cp| std.fs.path.basename(cp) else "spaceship.dfs";

        if (std.mem.eql(u8, base, "spaceship.dfs")) {
            snap.current_map = .deck_b;
            snap.active_room_id = 0;
            snap.player_x = p.z - 3.80;
            snap.player_z = 12.75 - p.x;
            snap.player_yaw_deg = self.camera.cur_pose.yaw + 90.0;
            snap.setZoneLabel("Bay 04 Office");
        } else if (std.mem.eql(u8, base, "corridor.dfs")) {
            snap.current_map = .deck_b;
            snap.player_x = p.x;
            snap.player_z = p.z + 8.85;
            if (self.links.stageOf("cabin_b02") == .ready and p.x < -1.05) {
                snap.active_room_id = 2;
                snap.setZoneLabel("Cabin B-02");
            } else {
                snap.active_room_id = 1;
                snap.setZoneLabel("Sector Corridor");
            }
        } else if (std.mem.eql(u8, base, "cabin.dfs")) {
            snap.current_map = .deck_b;
            snap.active_room_id = 2;
            snap.player_x = -1.72 + p.z;
            snap.player_z = 5.50 - p.x;
            snap.player_yaw_deg = self.camera.cur_pose.yaw + 90.0;
            snap.setZoneLabel("Cabin B-02");
        } else if (std.mem.eql(u8, base, "bulkhead.dfs")) {
            snap.current_map = .deck_b;
            snap.player_x = p.x;
            snap.player_z = p.z;
            if (p.x > 1.75) {
                if (p.z < -1.25) {
                    snap.active_room_id = 4;
                    snap.setZoneLabel("Lift B-North");
                } else {
                    snap.active_room_id = 5;
                    snap.setZoneLabel("Cargo Bay 02");
                }
            } else {
                snap.active_room_id = 3;
                snap.setZoneLabel("Pressure Bulkhead");
            }
        } else if (std.mem.eql(u8, base, "cargo_bay_02.dfs")) {
            snap.current_map = .deck_b;
            snap.active_room_id = 5;
            snap.player_x = 3.24 - p.z;
            snap.player_z = p.x;
            snap.player_yaw_deg = self.camera.cur_pose.yaw - 90.0;
            snap.setZoneLabel("Cargo Bay 02");
        } else if (std.mem.eql(u8, base, "lift_b_north.dfs")) {
            if (self.links.stageOf("deck_a") == .ready and p.z > 0.0) {
                snap.current_map = .deck_a;
                snap.player_x = p.x;
                snap.player_z = p.z;
                const da = deckARoomAt(p.x, p.z);
                snap.active_room_id = da.id;
                snap.setZoneLabel(da.label);
                mask |= MapUiMod.MapId.deck_a.bit();
            } else {
                snap.current_map = .deck_b;
                snap.active_room_id = 4;
                snap.player_x = 3.24 - p.z;
                snap.player_z = -2.10 + p.x;
                snap.player_yaw_deg = self.camera.cur_pose.yaw - 90.0;
                snap.setZoneLabel("Lift B-North");
            }
        } else if (std.mem.eql(u8, base, "deck_a.dfs")) {
            snap.current_map = .deck_a;
            snap.player_x = p.x;
            snap.player_z = p.z;
            const da = deckARoomAt(p.x, p.z);
            snap.active_room_id = da.id;
            snap.setZoneLabel(da.label);
        } else if (std.mem.eql(u8, base, "bridge_spine.dfs")) {
            snap.current_map = .deck_c;
            snap.active_room_id = 0;
            snap.player_x = p.x;
            snap.player_z = p.z;
            snap.setZoneLabel("Bridge Spine");
        } else if (std.mem.eql(u8, base, "command_bridge.dfs")) {
            snap.current_map = .deck_c;
            snap.active_room_id = 1;
            snap.player_x = p.x;
            snap.player_z = p.z - 8.15;
            snap.setZoneLabel("Command Bridge");
        } else if (std.mem.eql(u8, base, "astro_chart_lounge.dfs")) {
            snap.current_map = .deck_c;
            snap.active_room_id = 2;
            snap.player_x = p.x + 3.00;
            snap.player_z = p.z - 8.15;
            snap.setZoneLabel("Chart Lounge");
        } else if (std.mem.eql(u8, base, "tau9_space.dfs")) {
            snap.current_map = .tau9;
            snap.player_x = p.x;
            snap.player_z = p.z;
            snap.ship_loc = .tau9;
            snap.ship_x = p.x;
            snap.ship_z = p.z;
            snap.setZoneLabel("Tau-9 Flight");
        } else if (std.mem.eql(u8, base, "quincy_hub.dfs") or std.mem.startsWith(u8, base, "quincy-") or std.mem.startsWith(u8, base, "quincy_")) {
            snap.current_map = .quincy;
            snap.player_x = p.x;
            snap.player_z = p.z;
            snap.ship_loc = .quincy;
            snap.ship_x = self.state.getOrDefault("qtp_skiff_park_x", 0.0);
            snap.ship_z = self.state.getOrDefault("qtp_skiff_park_z", 14.0);
            snap.sub_ew_x = self.subway.ew.pos;
            snap.sub_ns_z = self.subway.ns.pos;
            snap.player_underground = self.camera.seated_ctrl.floor_y < -2.5;
            snap.qtp_route = @intFromFloat(m.clamp(self.state.getOrDefault("qtp_route", 0.0), 0.0, 6.0));
            if (jobs_mod.activeBeacon(&self.state)) |jb| {
                snap.job_active = true;
                snap.job_beacon_x = jb.x;
                snap.job_beacon_z = jb.z;
                snap.job_payout = jb.payout;
                snap.setJobLabel(jb.venue_label);
            }
            const arrivals = self.subway.nearestArrivals(p.x, p.z);
            snap.sub_ew_eta_min = arrivals.ew_eta_min;
            snap.sub_ns_eta_min = arrivals.ns_eta_min;
            snap.sub_ew_stop = arrivals.ew_stop;
            snap.sub_ns_stop = arrivals.ns_stop;
            const tc = tiles_mod.worldToTile(p, 80.0);
            snap.quincy_tile_x = tc.x;
            snap.quincy_tile_y = tc.y;
            for (self.tiles.active) |slot| {
                if (slot) |c| {
                    if (c.x >= -3 and c.x <= 8 and c.y >= -2 and c.y <= 2) {
                        const bit_idx: u6 = @intCast((c.y + 2) * 12 + (c.x + 3));
                        snap.quincy_loaded_tiles |= (@as(u64, 1) << bit_idx);
                    }
                }
            }
            for (self.camera.seated_ctrl.extra_bounds[0..self.camera.seated_ctrl.extra_count]) |eb| {
                if (snap.live_rect_count >= snap.live_rects.len) break;
                snap.live_rects[snap.live_rect_count] = .{
                    .min_x = eb.min_x,
                    .max_x = eb.max_x,
                    .min_z = eb.min_z,
                    .max_z = eb.max_z,
                };
                snap.live_rect_count += 1;
            }
            var zbuf: [32]u8 = undefined;
            const zlbl = if (snap.player_underground)
                "QTP Underground Metro"
            else if (p.x >= 280.0)
                "Renn Heavy Spaceport"
            else if (@abs(p.x) <= 26.5 and @abs(p.z) <= 26.5)
                "Quincy Apron"
            else
                std.fmt.bufPrint(&zbuf, "Quincy ({d},{d})", .{ tc.x, tc.y }) catch "Quincy City";
            snap.setZoneLabel(zlbl);
        } else {
            snap.current_map = .deck_b;
            snap.player_x = p.x;
            snap.player_z = p.z;
            snap.setZoneLabel("DEEP-89");
        }

        mask |= snap.current_map.bit();
        snap.available_mask = mask;

        snap.visited_rooms[@intFromEnum(MapUiMod.MapId.deck_a)] = @intFromFloat(@max(self.state.getOrDefault("map_rooms_a", 3.0), 0.0));
        snap.visited_rooms[@intFromEnum(MapUiMod.MapId.deck_b)] = @intFromFloat(@max(self.state.getOrDefault("map_rooms_b", 1.0), 0.0));
        snap.visited_rooms[@intFromEnum(MapUiMod.MapId.deck_c)] = @intFromFloat(@max(self.state.getOrDefault("map_rooms_c", 1.0), 0.0));
        const cur_idx = @intFromEnum(snap.current_map);
        if (cur_idx < 3) {
            snap.visited_rooms[cur_idx] |= (@as(u16, 1) << @intCast(@min(snap.active_room_id, 15)));
        }
        return snap;
    }

    fn deckARoomAt(x: f32, z: f32) struct { id: u8, label: []const u8 } {
        if (z < 0.0) return .{ .id = 0, .label = "Lift B-North" };
        if (x < -3.5) {
            if (z < 1.5) return .{ .id = 5, .label = "Fabrication Bay" };
            if (z > 9.5) return .{ .id = 6, .label = "Server Room" };
            return .{ .id = 2, .label = "Engineering Lab" };
        }
        if (x > 3.5) {
            if (z < 1.0) return .{ .id = 4, .label = "Storage Facilities" };
            return .{ .id = 3, .label = "Cargo Holds" };
        }
        if (z > 9.5) return .{ .id = 7, .label = "Indoor Garden" };
        return .{ .id = 1, .label = "Deck A Lobby" };
    }

    fn qtpRouteTarget(
        route: u8,
        p: m.Vec3,
        underground: bool,
        scheduled_slot: u8,
        job_beacon: ?jobs_mod.BeaconInfo,
    ) ?struct { x: f32, z: f32, label: []const u8 } {
        return switch (route) {
            1 => if (underground)
                .{ .x = 16.0, .z = -25.2, .label = "CENTRAL APRON PLATFORM" }
            else
                .{ .x = 20.3, .z = -8.0, .label = "CENTRAL SUBWAY ENTRANCE" },
            2 => if (underground and p.x >= 280.0)
                .{ .x = 332.0, .z = 0.0, .label = "SPACEPORT RAMP • EXIT EAST" }
            else if (underground)
                .{ .x = 320.0, .z = -18.2, .label = "DREADNAUGHT SPACEPORT STATION" }
            else if (p.x >= 280.0)
                blk: {
                    const slot = spaceport_mod.cartridgeSlot(scheduled_slot);
                    break :blk .{
                        .x = slot.x + 18.0,
                        .z = slot.walkway_z,
                        .label = if (scheduled_slot == spaceport_mod.SCHEDULED_SHIP_SLOT)
                            "TNS IRONCLAD • L1 BERTH 06"
                        else
                            "NEXT SCHEDULED SHIP • CARTRIDGE BERTH",
                    };
                }
            else
                .{ .x = 20.3, .z = -8.0, .label = "SUBWAY → SPACEPORT EXPRESS" },
            3 => .{ .x = 5.5, .z = 8.0, .label = "DEUTERIUM FUEL KIOSK" },
            4 => .{ .x = -5.5, .z = 6.0, .label = "QTP STATION CONTROL" },
            5 => .{ .x = jobs_mod.AGENCY_X, .z = jobs_mod.AGENCY_Z, .label = "QUINCY JOB AGENCY" },
            6 => if (job_beacon) |jb|
                .{ .x = jb.x, .z = jb.z, .label = jb.venue_label }
            else
                .{ .x = jobs_mod.AGENCY_X, .z = jobs_mod.AGENCY_Z, .label = "QUINCY JOB AGENCY" },
            else => null,
        };
    }

    fn recordCurrentRoomVisit(self: *App, snap: *const tablet_mod.map_ui_mod.MapSnapshot) void {
        const key: []const u8 = switch (snap.current_map) {
            .deck_a => "map_rooms_a",
            .deck_b => "map_rooms_b",
            .deck_c => "map_rooms_c",
            else => return,
        };
        const bit: u16 = @as(u16, 1) << @intCast(@min(snap.active_room_id, 15));
        const prev: u16 = @intFromFloat(@max(self.state.getOrDefault(key, if (snap.current_map == .deck_a) 3.0 else 1.0), 0.0));
        const next: u16 = prev | bit;
        if (next != prev) {
            self.state.setEx(key, @floatFromInt(next), true) catch {};
            if (snap.current_map == .deck_a) {
                self.state.setEx("map_vis_deck_a", 1.0, true) catch {};
            }
        }
    }

    fn loadSettingsFromState(self: *App) void {
        const view = self.state.getOrDefault("settings_third_person", 0.0);
        self.settings.view = if (view >= 0.5) .third_person else .first_person;
        self.settings.mouse_sens = m.clamp(self.state.getOrDefault("settings_mouse_sens", 1.0), 0.25, 3.0);
        self.settings.invert_y = self.state.getOrDefault("settings_invert_y", 0.0) >= 0.5;
        self.settings.fov_deg = m.clamp(self.state.getOrDefault("settings_fov", 58.0), 40.0, 85.0);
        self.guide_collapsed = self.state.getOrDefault("ui_guide_collapsed", 0.0) >= 0.5;
        self.tablet.setLoaded(self.state.getOrDefault("ui_tablet_loaded", 1.0) >= 0.5);
    }

    fn persistSettings(self: *App) void {
        self.state.setEx("settings_third_person", if (self.settings.view == .third_person) 1.0 else 0.0, true) catch {};
        self.state.setEx("settings_mouse_sens", self.settings.mouse_sens, true) catch {};
        self.state.setEx("settings_invert_y", if (self.settings.invert_y) 1.0 else 0.0, true) catch {};
        self.state.setEx("settings_fov", self.settings.fov_deg, true) catch {};
        self.state.setEx("ui_guide_collapsed", if (self.guide_collapsed) 1.0 else 0.0, true) catch {};
        self.state.setEx("ui_tablet_loaded", if (self.tablet.loaded) 1.0 else 0.0, true) catch {};
    }

    fn persistUiVisibility(self: *App) void {
        self.persistSettings();
        self.persistSave();
    }

    fn isOnQuincySurface(self: *const App) bool {
        const cp = self.current_path orelse return false;
        const base = std.fs.path.basename(cp);
        return std.mem.eql(u8, base, "quincy_hub.dfs") or std.mem.startsWith(u8, base, "quincy-");
    }

    fn canDispatchQuincyFuelDrone(self: *const App) bool {
        if (!self.isOnQuincySurface()) return false;
        if (self.fuel_drone.active or self.crash_active or self.train_death_active or self.transition != null) return false;
        if (self.inSkiff() and self.camera.craft_class == .dreadnaught) return false;
        if (self.inSkiff() and !self.camera.cockpit_locked and self.camera.active_mode == .vehicle) {
            if (self.camera.velocity().len() > 2.5) return false;
        }
        return true;
    }

    fn currentQuincySkiffMount(self: *const App) m.Mat4 {
        if (self.inSkiff() and self.camera.craft_class == .skiff) {
            return avatar_mod.craftMount(
                self.skiffAnchorEye(),
                spaceport_mod.SKIFF_SEAT_EYE_LOCAL,
                self.camera.hull_right,
                self.camera.hull_up,
                self.camera.hull_fwd,
            );
        }
        const park_x = self.state.getOrDefault("qtp_skiff_park_x", 0.0);
        const park_y = self.state.getOrDefault("qtp_skiff_park_y", 0.0);
        const park_z = self.state.getOrDefault("qtp_skiff_park_z", 14.0);
        return avatar_mod.cockpitMatrix(
            m.Vec3.init(park_x, park_y, park_z),
            m.Vec3.init(1.0, 0.0, 0.0),
            m.Vec3.init(0.0, 1.0, 0.0),
            m.Vec3.init(0.0, 0.0, -1.0),
        );
    }

    fn finishFuelDroneDelivery(self: *App, skipped: bool) void {
        const final_fuel = if (skipped) self.fuel_drone.skip() else self.fuel_drone.target_fuel;
        const start_fuel = self.fuel_drone.start_fuel;
        self.state.setEx(vehicle_mod.FUEL_VAR, final_fuel, true) catch {};
        self.state.setRuntime("skiff_cutscene_hide", 0.0, true) catch {};
        self.state.setRuntime("drone_refuel_active", 0.0, true) catch {};
        self.state.setRuntime(bank_mod.QUINCY_DRONE_BUSY_VAR, 0.0, true) catch {};
        self.persistSave();
        const added_pct = @max((final_fuel - start_fuel) * 100.0, 0.0);
        self.showToastFmt(
            "Emergency fuel delivered (+{d:.0}% -> {d:.0}%) — skiff ready for liftoff",
            .{ added_pct, final_fuel * 100.0 },
        );
    }

    fn stepFuelDroneCutscene(self: *App, dt: f32) void {
        if (!self.fuel_drone.active) return;
        const ev = self.fuel_drone.step(dt);
        self.state.setEx(vehicle_mod.FUEL_VAR, self.fuel_drone.current_fuel, true) catch {};
        const ap = self.fuel_drone.animParams();
        self.state.setRuntime("skiff_cutscene_hide", 1.0, true) catch {};
        self.state.setRuntime("drone_refuel_active", if (ap.clamp_lock >= 0.5) 1.0 else 0.0, true) catch {};
        self.state.setRuntime("drone_thruster", ap.thruster, true) catch {};
        self.state.setRuntime("drone_hose_ext", ap.hose_ext, true) catch {};
        self.state.setRuntime("drone_clamp_lock", ap.clamp_lock, true) catch {};
        self.state.setRuntime("drone_flow", ap.flow, true) catch {};
        self.state.setRuntime("drone_flow_phase", ap.flow_phase, true) catch {};
        self.state.setRuntime("drone_tank_level", ap.tank_level, true) catch {};
        self.state.setRuntime("drone_done", ap.done, true) catch {};

        if (ev.clamp_locked) {
            audio.rcsValvePop(0.85);
            audio.beep(660.0, 95, 0);
        }
        if (ev.flow_started) {
            audio.beep(520.0, 120, 1);
        }
        if (ev.pump_tick) {
            const pct = m.clamp(self.fuel_drone.current_fuel, 0.0, 1.0);
            audio.beep(420.0 + pct * 360.0, 48, 0);
        }
        if (ev.transfer_complete) {
            audio.beep(880.0, 140, 0);
        }
        if (ev.detached) {
            audio.rcsValvePop(0.70);
        }
        if (ev.finished) {
            self.finishFuelDroneDelivery(false);
        }
    }

    fn processFuelCommerce(self: *App) void {
        self.state.setRuntime(
            bank_mod.QUINCY_DRONE_AVAIL_VAR,
            if (self.canDispatchQuincyFuelDrone()) 1.0 else 0.0,
            true,
        ) catch {};
        self.state.setRuntime(
            bank_mod.QUINCY_DRONE_BUSY_VAR,
            if (self.fuel_drone.active) 1.0 else 0.0,
            true,
        ) catch {};

        const drone_req = self.state.getOrDefault(bank_mod.DRONE_FUEL_REQUEST_VAR, 0.0);
        if (drone_req >= 0.5) {
            self.state.setEx(bank_mod.DRONE_FUEL_REQUEST_VAR, 0.0, true) catch {};
            const tier_id: u8 = @intFromFloat(@min(drone_req, 2.0));
            if (tier_id == 0) {
                self.showToast("Invalid emergency fuel drone order");
            } else if (self.fuel_drone.active) {
                self.showToast("Emergency fuel drone already en route");
            } else if (!self.isOnQuincySurface()) {
                const cp = self.current_path orelse "";
                const base = std.fs.path.basename(cp);
                if (std.mem.startsWith(u8, base, "quincy_int_") or std.mem.eql(u8, base, "quincy_subway.dfs")) {
                    self.showToast("Step outside onto Quincy's surface to dispatch the emergency fuel drone");
                } else {
                    self.showToast("Emergency fuel drone only dispatches while landed on Quincy");
                }
            } else if (self.inSkiff() and self.camera.craft_class == .dreadnaught) {
                self.showToast("Dreadnaughts run on heavy fusion reactors — no deuterium drone needed");
            } else if (self.inSkiff() and !self.camera.cockpit_locked and self.camera.active_mode == .vehicle and self.camera.velocity().len() > 2.5) {
                self.showToast("Touch down on Quincy before dispatching an emergency fuel drone");
            } else {
                const tier: vehicle_mod.DroneFuelTier = @enumFromInt(tier_id - 1);
                const cur_fuel = self.state.getOrDefault(vehicle_mod.FUEL_VAR, vehicle_mod.START_FUEL);
                if (cur_fuel >= 0.99) {
                    self.showToast("Skiff fuel tank is already full (100%)");
                } else if (vehicle_mod.chargeEmergencyFuelDrone(&self.state, tier)) |charge| {
                    // If the pilot was hovering nearly motionless near a Quincy surface, settle softly onto the deck.
                    if (self.inSkiff() and self.camera.craft_class == .skiff and !self.camera.cockpit_locked and self.camera.active_mode == .vehicle) {
                        const p = self.camera.fly_ctrl.pos;
                        const floor_y = self.skiffGroundFloor(p.x, p.z, p.y) orelse @max(p.y - 1.28, 0.0);
                        self.landSkiff(p, floor_y);
                    }
                    bank_mod.appendTxn(&self.state, .drone_fuel, -charge.cost);
                    self.persistSave();
                    self.tablet.expanded = false;
                    self.active_computer_idx = null;
                    self.inventory_open = false;
                    self.overlay_open = false;
                    self.show_help_modal = false;
                    self.clearMovementInputs();
                    const skiff_mount = self.currentQuincySkiffMount();
                    const was_boarded = self.inSkiff() and self.camera.craft_class == .skiff;
                    self.fuel_drone.start(skiff_mount, charge.start_fuel, charge.target_fuel, charge.cost, was_boarded);
                    self.state.setRuntime(bank_mod.QUINCY_DRONE_BUSY_VAR, 1.0, true) catch {};
                    self.state.setRuntime("skiff_cutscene_hide", 1.0, true) catch {};
                    audio.beep(740.0, 90, 0);
                } else {
                    self.showToastFmt("Not enough credits for {s} (need {d:.0} CR)", .{ tier.label(), tier.cost() });
                }
            }
        }

        const tow_request = self.state.getOrDefault(bank_mod.TOW_REQUEST_VAR, 0.0);
        if (tow_request >= 0.5) {
            self.state.setEx(bank_mod.TOW_REQUEST_VAR, 0.0, true) catch {};
            const provider_id: u8 = @intFromFloat(@min(tow_request, 3.0));
            if (provider_id == 0) {
                self.showToast("Invalid QTP tow provider request");
                return;
            }
            const provider: vehicle_mod.TowProvider = @enumFromInt(provider_id - 1);
            const at_quincy = if (self.current_path) |cp| blk: {
                const base = std.fs.path.basename(cp);
                break :blk std.mem.eql(u8, base, "quincy_hub.dfs") or std.mem.startsWith(u8, base, "quincy-");
            } else false;
            const qtp_range = if (at_quincy)
                true
            else if (self.isScene("tau9_space.dfs"))
                self.camera.fly_ctrl.pos.sub(QUINCY_SPACE_POS).len() <= 10000.0
            else
                false;
            if (!qtp_range) {
                self.showToast("QTP tow signal out of range — providers rescue within 10 km of Quincy");
            } else if (self.state.getOrDefault(vehicle_mod.FUEL_VAR, vehicle_mod.START_FUEL) > 0.02) {
                self.showToast("Tow unavailable — skiff still has fuel");
            } else if (vehicle_mod.offerTowFrom(&self.state, provider)) {
                const charge = provider.cost();
                bank_mod.appendTxn(&self.state, .tow, -charge);
                self.persistSave();
                self.showToastFmt("{s} dispatched — {d:.0} cr charged, 15% fuel restored", .{ provider.label(), charge });
            } else {
                self.showToastFmt("{s} declined — tow already used or insufficient credits", .{provider.label()});
            }
        }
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

    fn processQuincyJobs(self: *App, dt: f32) void {
        const ev = jobs_mod.step(&self.state, dt);
        switch (ev.kind) {
            .none => {},
            .accepted => {
                // Lock the tablet map & HUD beacon directly onto the accepted job.
                self.state.setEx("qtp_route", 6.0, true) catch {};
                self.persistSave();
                audio.beep(880.0, 55, 1);
                self.showToast(ev.message());
            },
            .on_cooldown => {
                audio.beep(320.0, 70, 1);
                self.showToast(ev.message());
            },
            .progress => {
                self.state.setEx("qtp_route", 6.0, true) catch {};
                self.persistSave();
                audio.beep(780.0, 45, 1);
                self.showToast(ev.message());
            },
            .completed => {
                self.persistSave();
                audio.beep(1046.0, 90, 1);
                self.showToast(ev.message());
            },
        }
    }

    fn isScene(self: *const App, suffix: []const u8) bool {
        const cp = self.current_path orelse return false;
        return std.mem.endsWith(u8, cp, suffix);
    }

    fn forceFirstPerson(self: *const App) bool {
        return self.inSkiff();
    }

    /// Aboard the skiff or a piloted Dreadnaught: cabin/bridge + hull welded to attitude; supports 1st-person and 3rd-person chaser.
    fn inSkiff(self: *const App) bool {
        return self.camera.cockpit_locked or
            self.camera.active_mode == .vehicle or
            self.state.getOrDefault(vehicle_mod.BOARDED_VAR, 0.0) >= 0.5 or
            self.state.getOrDefault(spaceport_mod.DREAD_BOARDED_VAR, 0.0) >= 0.5;
    }

    fn toggleViewPerspective(self: *App) void {
        self.settings.view = if (self.settings.view == .first_person) .third_person else .first_person;
        self.persistSettings();
        self.persistSave();
        if (self.inSkiff()) {
            self.showToast(if (self.settings.view == .third_person)
                "Skiff View: 3rd-Person Chase Camera (Scroll to zoom, V for Cockpit)"
            else
                "Skiff View: 1st-Person Cockpit (V for Chase Camera)");
        } else {
            self.showToastFmt("Camera View: {s} (V to toggle)", .{self.settings.view.label()});
        }
    }

    fn skiffAnchorEye(self: *const App) m.Vec3 {
        if (self.camera.active_mode == .vehicle) return self.camera.fly_ctrl.pos;
        if (self.camera.cockpit_locked) return self.camera.seated_ctrl.seat_anchor;
        return self.camera.cur_pose.pos;
    }

    /// Current skiff eye expressed in Cargo Bay 02 local coordinates, if in a Cargo Bay / Tau-9 scene.
    fn bayLocalPos(self: *const App) ?m.Vec3 {
        const p = self.skiffAnchorEye();
        if (self.isScene("tau9_space.dfs") or self.isScene("cargo_bay_02.dfs")) return p;
        if (self.isScene("bulkhead.dfs")) return bulkheadToSpacePoint(p);
        return null;
    }

    fn skiffMaxChaseDist(self: *const App) f32 {
        if (self.camera.craft_class == .dreadnaught) return 195.0;
        if (self.bayLocalPos()) |bp| {
            if (@abs(bp.x) < 2.8 and bp.y > -0.3 and bp.y < 4.1 and bp.z > -12.5 and bp.z < 0.5) {
                const t = m.clamp((-bp.z - 6.2) / 6.3, 0.0, 1.0);
                return 4.3 + t * 11.7;
            }
        }
        return 16.0;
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

    fn loadDreadCabin(self: *App) void {
        const path = "workspaces/dreadnaught_bridge.dfs";
        const src = Io.Dir.cwd().readFileAllocOptions(
            self.io,
            path,
            self.gpa,
            .limited(4 * 1024 * 1024),
            .of(u8),
            0,
        ) catch return;
        defer self.gpa.free(src);
        var parsed = dfs_parser.parseScene(self.gpa, src, path) catch return;
        switch (parsed) {
            .err => |*diag| {
                std.debug.print("space: dreadnaught bridge: {s}\n", .{diag.owned_msg});
                diag.deinit();
                return;
            },
            .ok => |scene| {
                self.dread_scene = scene;
            },
        }
        const sc = if (self.dread_scene) |*s| s else return;
        var comp = eval.compileWorkspace(self.gpa, sc) catch {
            sc.deinit();
            self.dread_scene = null;
            return;
        };
        if (!self.renderer.uploadDreadMesh(comp.vertices, comp.indices)) {
            comp.deinit();
            if (self.dread_scene) |*s| s.deinit();
            self.dread_scene = null;
            return;
        }
        self.dread_compiled = comp;
        self.dread_ready = true;
    }

    fn loadDroneMesh(self: *App) void {
        const path = "workspaces/fuel_drone.dfs";
        const src = Io.Dir.cwd().readFileAllocOptions(
            self.io,
            path,
            self.gpa,
            .limited(2 * 1024 * 1024),
            .of(u8),
            0,
        ) catch |err| {
            std.debug.print("space: fuel drone not loaded ({s})\n", .{@errorName(err)});
            return;
        };
        defer self.gpa.free(src);
        var parsed = dfs_parser.parseScene(self.gpa, src, path) catch |err| {
            std.debug.print("space: fuel drone parse failed ({s})\n", .{@errorName(err)});
            return;
        };
        switch (parsed) {
            .err => |*diag| {
                std.debug.print("space: fuel drone: {s}\n", .{diag.owned_msg});
                diag.deinit();
                return;
            },
            .ok => |scene| {
                self.drone_scene = scene;
            },
        }
        const sc = if (self.drone_scene) |*s| s else return;
        var comp = eval.compileWorkspace(self.gpa, sc) catch |err| {
            std.debug.print("space: fuel drone compile failed ({s})\n", .{@errorName(err)});
            sc.deinit();
            self.drone_scene = null;
            return;
        };
        if (!self.renderer.uploadDroneMesh(comp.vertices, comp.indices)) {
            comp.deinit();
            if (self.drone_scene) |*s| s.deinit();
            self.drone_scene = null;
            return;
        }
        self.drone_compiled = comp;
        self.drone_ready = true;
    }

    /// The cabin/bridge mesh that flies with the pilot. On from the moment they sit, so the ship cannot be left behind.
    fn flightCabinActive(self: *const App) bool {
        if (!self.inSkiff()) return false;
        return if (self.camera.craft_class == .dreadnaught) self.dread_ready else self.pit_ready;
    }

    fn assignedBayWorldPos(self: *const App) ?struct { dock: spaceport_mod.DockSpec, hold_eye: m.Vec3, keel_center: m.Vec3 } {
        if (self.camera.craft_class != .dreadnaught) return null;
        if (self.spaceport.held_dock != null or self.spaceport.capture_active) return null;
        const dock_idx = self.spaceport.assigned_return_dock orelse return null;
        const is_qtp = self.isScene("quincy_hub.dfs");
        const is_tau9 = self.isScene("tau9_space.dfs");
        if (!is_qtp and !is_tau9) return null;
        const dock = spaceport_mod.dockSpec(dock_idx);
        const offset = if (is_tau9) QUINCY_SPACE_POS else m.Vec3.zero;
        return .{
            .dock = dock,
            .hold_eye = dock.holdEye(.dreadnaught).add(offset),
            .keel_center = m.Vec3.init(spaceport_mod.DOCK_HOLD_X, dock.keel_y + 7.5, dock.lane_z).add(offset),
        };
    }

    fn landingBeacon(self: *const App) m.Vec3 {
        if (self.assignedBayWorldPos()) |bay| {
            return bay.hold_eye;
        }
        const ship = self.skiffAnchorEye();
        if (self.isScene("quincy_hub.dfs")) {
            if (self.camera.active_mode == .vehicle and ship.y > 14.0 and self.camera.hull_fwd.z > 0.25) {
                return QUINCY_SPACE_POS.scale(-1.0);
            }
            return m.Vec3.init(0.0, 1.35, 13.65);
        }
        if (self.isScene("tau9_space.dfs")) {
            const deep_berth = m.Vec3.init(0.0, 1.55, -6.0);
            const quincy_pad = QUINCY_SPACE_POS.add(m.Vec3.init(0.0, 2.0, 13.65));
            const to_deep = deep_berth.sub(ship);
            if (self.has_left_bay and ship.z < -25.0 and to_deep.lenSq() > 1.0) {
                if (self.camera.hull_fwd.dot(to_deep.normalize()) > 0.35) return deep_berth;
            }
            return quincy_pad;
        }
        if (self.isScene("bulkhead.dfs")) {
            return spaceToBulkheadPoint(QUINCY_SPACE_POS);
        }
        return QUINCY_SPACE_POS;
    }

    fn availableAutopilotLanding(self: *const App) ?struct { pos: m.Vec3, station: bool } {
        if (self.camera.active_mode != .vehicle or self.camera.craft_class != .skiff) return null;
        const ship = self.camera.fly_ctrl.pos;
        if (self.isScene("tau9_space.dfs")) {
            const station = m.Vec3.init(0.0, 1.55, -6.0);
            const quincy = QUINCY_SPACE_POS.add(m.Vec3.init(0.0, 2.0, 13.65));
            const station_d2 = station.sub(ship).lenSq();
            const quincy_d2 = quincy.sub(ship).lenSq();
            if (station_d2 <= 50.0 * 50.0 and self.has_left_bay) {
                return .{ .pos = station, .station = true };
            }
            if (quincy_d2 <= 50.0 * 50.0) {
                return .{ .pos = quincy, .station = false };
            }
            return null;
        }
        if (self.isScene("quincy_hub.dfs")) {
            if (self.spaceport.held_dock != null) return null;
            const apron = m.Vec3.init(0.0, 1.35, 13.65);
            if (apron.sub(ship).lenSq() <= 50.0 * 50.0) {
                return .{ .pos = apron, .station = false };
            }
        }
        return null;
    }

    fn toggleAutopilot(self: *App) void {
        if (!self.inSkiff() or self.camera.active_mode != .vehicle) {
            self.showToast("Autopilot is available only while flying the skiff");
            return;
        }
        if (self.autopilot_active) {
            self.autopilot_active = false;
            self.autopilot_target = null;
            self.camera.throttle = 0.0;
            self.showToast("Autopilot OFF");
            return;
        }
        const landing = self.availableAutopilotLanding() orelse {
            self.showToast("No available landing spot within 50 m");
            return;
        };
        self.autopilot_active = true;
        self.autopilot_target = landing.pos;
        self.autopilot_station = landing.station;
        self.camera.throttle = 0.0;
        self.showToast(if (landing.station) "Autopilot ON — DEEP-89 berth locked" else "Autopilot ON — Quincy apron locked");
    }

    fn stepAutopilot(self: *App, dt: f32) void {
        if (!self.autopilot_active) return;
        const target = self.autopilot_target orelse {
            self.autopilot_active = false;
            return;
        };
        if (self.camera.active_mode != .vehicle or self.camera.craft_class != .skiff) {
            self.autopilot_active = false;
            self.autopilot_target = null;
            return;
        }
        const delta = target.sub(self.camera.fly_ctrl.pos);
        const dist = delta.len();
        if (dist > 2.0) {
            const step = @min(dist, 18.0 * m.clamp(dt, 0.001, 0.1));
            self.camera.fly_ctrl.pos = self.camera.fly_ctrl.pos.add(delta.scale(step / @max(dist, 0.001)));
            self.camera.airspeed = 0.0;
            self.camera.throttle = 0.0;
            return;
        }

        self.camera.fly_ctrl.pos = target;
        self.camera.airspeed = 0.0;
        self.camera.throttle = 0.0;
        self.camera.strafe_velocity = m.Vec3.zero;
        self.autopilot_active = false;
        self.autopilot_target = null;
        if (self.autopilot_station) {
            self.state.setEx("hangar_doors_open", 0.0, true) catch {};
            self.state.setEx("station_sealed", 1.0, true) catch {};
            self.state.setRuntime("bay_pressure", 0.0, true) catch {};
            self.state.setRuntime("bay_clear", 1.0, true) catch {};
            self.camera.enterCockpit(m.Vec3.init(0.0, 1.28, -5.75), 0.0, -8.0);
            self.showToast("Autopilot landed at DEEP-89 — station doors sealed");
        } else {
            self.camera.enterCockpit(m.Vec3.init(0.0, 1.28, 13.65), 0.0, -6.0);
            self.landed_skiff_pos = m.Vec3.init(target.x, 0.0, target.z);
            self.landed_skiff_floor_y = 0.0;
            self.showToast("Autopilot landed on Quincy's Central Apron");
        }
    }

    fn recordSkiffCheckpoint(self: *App, kind: SkiffCheckpoint, seat_eye: m.Vec3, yaw_deg: f32) void {
        self.skiff_checkpoint = kind;
        self.skiff_checkpoint_pos = seat_eye;
        self.skiff_checkpoint_yaw = yaw_deg;
        self.skiff_checkpoint_fuel = self.state.getOrDefault(vehicle_mod.FUEL_VAR, vehicle_mod.START_FUEL);
        self.state.setEx(vehicle_mod.CHECKPOINT_KIND_VAR, @floatFromInt(@intFromEnum(kind)), true) catch {};
        self.state.setEx(vehicle_mod.CHECKPOINT_X_VAR, seat_eye.x, true) catch {};
        self.state.setEx(vehicle_mod.CHECKPOINT_Y_VAR, seat_eye.y, true) catch {};
        self.state.setEx(vehicle_mod.CHECKPOINT_Z_VAR, seat_eye.z, true) catch {};
        self.state.setEx(vehicle_mod.CHECKPOINT_YAW_VAR, yaw_deg, true) catch {};
        self.state.setEx(vehicle_mod.CHECKPOINT_FUEL_VAR, self.skiff_checkpoint_fuel, true) catch {};
        self.persistSave();
    }

    fn setQuincySkiffParking(self: *App, seat_eye: m.Vec3, floor_y: f32) void {
        self.state.setEx("qtp_skiff_park_x", seat_eye.x, true) catch {};
        self.state.setEx("qtp_skiff_park_y", floor_y, true) catch {};
        self.state.setEx("qtp_skiff_park_z", seat_eye.z + 0.35, true) catch {};
        self.state.setEx("qtp_skiff_park_yaw", self.landed_skiff_yaw_deg, true) catch {};
        self.persistSave();
    }

    fn skiffGroundFloor(self: *const App, x: f32, z: f32, ship_eye_y: f32) ?f32 {
        var best_floor: ?f32 = null;
        var best_error: f32 = std.math.inf(f32);
        const primary = cam_mod.WalkBounds{
            .min_x = self.camera.seated_ctrl.bounds_min_x,
            .max_x = self.camera.seated_ctrl.bounds_max_x,
            .min_z = self.camera.seated_ctrl.bounds_min_z,
            .max_z = self.camera.seated_ctrl.bounds_max_z,
            .y0 = 0.0,
            .y1 = 0.0,
            .ramp_axis = 0,
        };
        if (self.camera.seated_ctrl.has_bounds and primary.contains(x, z)) {
            const error_y = @abs(ship_eye_y - (1.28 + primary.floorAt(x, z)));
            best_floor = primary.floorAt(x, z);
            best_error = error_y;
        }
        for (self.camera.seated_ctrl.extra_bounds[0..self.camera.seated_ctrl.extra_count]) |rect| {
            if (!rect.contains(x, z)) continue;
            const floor_y = rect.floorAt(x, z);
            // Do not mistake subway platforms/tracks for skiff landing ground.
            if (floor_y < -1.0) continue;
            const error_y = @abs(ship_eye_y - (1.28 + floor_y));
            if (error_y < best_error) {
                best_floor = floor_y;
                best_error = error_y;
            }
        }
        return best_floor;
    }

    /// Sweep the skiff's pilot eye through this frame's path so fast motion cannot
    /// skip a thin or streamed walkable surface between two frame samples.
    fn sweepSkiffGround(self: *const App, from: m.Vec3, to: m.Vec3) ?SkiffGroundImpact {
        const path = to.sub(from);
        const steps: usize = @intFromFloat(@max(1.0, @min(128.0, @ceil(path.len() / 0.45))));
        const velocity = self.camera.velocity();
        var previous_pos = from;
        var previous_clearance: ?f32 = null;
        var previous_floor: f32 = 0.0;

        for (0..steps + 1) |i| {
            const t: f32 = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(steps));
            const sample = from.add(path.scale(t));
            const floor_y = self.skiffGroundFloor(sample.x, sample.z, sample.y) orelse {
                previous_clearance = null;
                previous_pos = sample;
                continue;
            };
            const clearance = sample.y - (floor_y + 1.28);
            const crossed_surface = if (previous_clearance) |prev| prev > 0.0 and clearance <= 0.0 else false;
            const already_penetrating = clearance < -0.04 and velocity.y <= 0.0;
            const downward_start_contact = i == 0 and clearance <= 0.0 and
                (velocity.y < -0.05 or to.y < from.y);

            if (crossed_surface or already_penetrating or downward_start_contact) {
                var impact_pos = sample;
                var impact_floor = floor_y;
                if (crossed_surface) {
                    const prev_clearance = previous_clearance.?;
                    const denom = prev_clearance - clearance;
                    const blend = if (denom > 1e-5) m.clamp(prev_clearance / denom, 0.0, 1.0) else 1.0;
                    impact_pos = previous_pos.add(sample.sub(previous_pos).scale(blend));
                    impact_floor = m.lerp(previous_floor, floor_y, blend);
                }
                impact_pos.y = impact_floor + 1.28 + 0.025;
                return .{ .pos = impact_pos, .floor_y = impact_floor };
            }

            previous_pos = sample;
            previous_clearance = clearance;
            previous_floor = floor_y;
        }
        return null;
    }

    fn landSkiff(self: *App, pos: m.Vec3, floor_y: f32) void {
        const seat_ground_y = floor_y + 1.28;
        const yaw = std.math.radiansToDegrees(self.camera.hull_yaw);
        self.skiff_ground_bounce_active = false;
        self.camera.enterCockpit(m.Vec3.init(pos.x, seat_ground_y, pos.z), yaw, -6.0);
        self.landed_skiff_pos = m.Vec3.init(pos.x, floor_y, pos.z);
        self.landed_skiff_floor_y = floor_y;
        self.landed_skiff_yaw_deg = std.math.radiansToDegrees(self.camera.cur_pose.yaw);
        self.setQuincySkiffParking(m.Vec3.init(pos.x, seat_ground_y, pos.z), floor_y);
        self.persistSave();
        self.showToast(if (pos.x >= 260.0 and @abs(pos.z) <= 215.0)
            "Ground touchdown inside Quincy's Spaceport shield — disembark is safe"
        else
            "Ground touchdown inside Quincy's shield — disembark is safe");
    }

    fn bounceSkiffFromGround(self: *App, impact_pos: m.Vec3, floor_y: f32, impact_speed: f32) void {
        const incoming = self.camera.velocity();
        self.skiff_damage = vehicle_mod.accumulateImpactDamage(self.skiff_damage, impact_speed);
        self.state.setRuntime("skiff_hull_damage", self.skiff_damage, true) catch {};
        self.camera.fly_ctrl.pos = impact_pos;

        const tangent_scale = m.clamp(0.86 - self.skiff_damage / 260.0, 0.48, 0.86);
        const bounce_y = m.clamp(@max(2.4, @abs(@min(incoming.y, 0.0)) * 0.52), 2.4, 18.0);
        const outgoing = m.Vec3.init(incoming.x * tangent_scale, bounce_y, incoming.z * tangent_scale);
        self.camera.airspeed = outgoing.dot(self.camera.hull_fwd);
        self.camera.strafe_velocity = outgoing.sub(self.camera.hull_fwd.scale(self.camera.airspeed));
        self.camera.throttle = 0.0;
        self.camera.reverse_hold = 0.0;
        self.skiff_ground_bounce_active = true;
        self.skiff_bounce_floor_y = floor_y;
        self.autopilot_active = false;
        self.autopilot_target = null;
        self.showToastFmt("HARD BOUNCE • HULL {d:.0}% • SPEED {d:.0} m/s", .{ self.skiff_damage, impact_speed });
    }

    fn beginSkiffCrash(self: *App, impact_speed: f32) void {
        if (self.camera.craft_class != .skiff or self.crash_active) return;
        self.skiff_damage = vehicle_mod.MAX_HULL_DAMAGE;
        const fuel = self.state.getOrDefault(vehicle_mod.FUEL_VAR, vehicle_mod.START_FUEL);
        self.crash_explosion_energy = vehicle_mod.explosionEnergy(impact_speed, fuel, self.skiff_damage);
        self.crash_duration = 4.0 + self.crash_explosion_energy * 1.2;
        self.crash_active = true;
        self.crash_timer = self.crash_duration;
        self.camera.throttle = 0.0;
        self.camera.airspeed = 0.0;
        self.camera.strafe_velocity = m.Vec3.zero;
        self.camera.resetThrusters();
        self.clearMovementInputs();
        self.skiff_ground_bounce_active = false;
        self.autopilot_active = false;
        self.autopilot_target = null;
        self.settings.view = .third_person;
        self.camera.chase_dist = @max(self.camera.chase_dist, 12.0);
        self.persistSettings();
        self.persistSave();
        self.state.setRuntime("skiff_hull_damage", self.skiff_damage, true) catch {};
        audio.setThrusters(0.0, 0.0);
        self.showToastFmt(
            "SKIFF DESTROYED • IMPACT {d:.0} m/s • FUEL {d:.0}% • AUTO-RESPAWN",
            .{ impact_speed, fuel * 100.0 },
        );
    }

    fn respawnSkiffCheckpoint(self: *App) void {
        if (!self.crash_active) return;
        const checkpoint = self.skiff_checkpoint;
        var eye = self.skiff_checkpoint_pos;
        const yaw = self.skiff_checkpoint_yaw;
        const fwd = cam_mod.lookForward(std.math.degreesToRadians(yaw), 0.0);
        const up = m.Vec3.up;
        const right = fwd.cross(up).normalize();
        const hull_up = right.cross(fwd).normalize();

        const ok = switch (checkpoint) {
            .deep89_cargo => self.seamlessSwapHost(
                "bulkhead.dfs",
                eye,
                fwd,
                right,
                hull_up,
                true,
                true,
                0.0,
            ),
            .quincy_ground => self.seamlessSwapHost(
                "quincy_hub.dfs",
                eye,
                fwd,
                right,
                hull_up,
                true,
                false,
                null,
            ),
            .none => false,
        };
        if (!ok) {
            // A fresh run without a saved departure point uses the known Quincy apron.
            eye = m.Vec3.init(0.0, 1.28, 13.65);
            if (!self.seamlessSwapHost(
                "quincy_hub.dfs",
                eye,
                m.Vec3.init(0.0, 0.0, -1.0),
                m.Vec3.init(1.0, 0.0, 0.0),
                m.Vec3.up,
                true,
                false,
                null,
            )) return;
        }

        switch (checkpoint) {
            .deep89_cargo => {
                self.state.setEx("station_sealed", 0.0, true) catch {};
                self.state.setEx("hangar_doors_open", 0.0, true) catch {};
                self.state.setEx(vehicle_mod.FUEL_LINE_VAR, 0.0, true) catch {};
                self.state.setRuntime("bay_pressure", 1.0, true) catch {};
                self.state.setRuntime("bay_clear", 0.0, true) catch {};
                self.state.setRuntime("cargo_bay_entry_unlocked", 0.0, true) catch {};
                self.has_left_bay = false;
            },
            .quincy_ground, .none => {
                const floor_y = @max(eye.y - 1.28, 0.0);
                self.setQuincySkiffParking(eye, floor_y);
                self.landed_skiff_pos = m.Vec3.init(eye.x, floor_y, eye.z);
                self.landed_skiff_floor_y = floor_y;
                self.landed_skiff_yaw_deg = yaw;
            },
        }
        self.state.setEx(vehicle_mod.FUEL_VAR, self.skiff_checkpoint_fuel, true) catch {};
        self.camera.craft_class = .skiff;
        self.camera.throttle = 0.0;
        self.camera.airspeed = 0.0;
        self.camera.strafe_velocity = m.Vec3.zero;
        self.camera.resetThrusters();
        self.skiff_damage = 0.0;
        self.skiff_ground_bounce_active = false;
        self.state.setRuntime("skiff_hull_damage", 0.0, true) catch {};
        self.crash_active = false;
        self.crash_timer = 0.0;
        self.crash_duration = 0.0;
        self.crash_explosion_energy = 0.0;
        self.landed_skiff_pos = null;
        self.landed_skiff_yaw_deg = 0.0;
        self.persistSave();
        self.showToast("Respawned at departure checkpoint — your skiff is ready");
    }

    pub const TRAIN_DEATH_COUNTDOWN_SEC: f32 = 5.0;

    fn beginTrainDeath(self: *App, line: spaceport_mod.RidingCar, impact_speed: f32) void {
        if (self.train_death_active or self.crash_active or self.transition != null) return;
        self.train_death_active = true;
        self.train_death_duration = TRAIN_DEATH_COUNTDOWN_SEC;
        self.train_death_timer = TRAIN_DEATH_COUNTDOWN_SEC;
        self.train_death_speed = impact_speed;
        self.train_death_line = line;
        self.train_death_last_sec = 5;
        self.subway.resetRiding();
        self.rest_pose = null;
        self.active_computer_idx = null;
        self.inventory_open = false;
        self.place_mode = false;
        self.place_anim.active = false;
        self.press_place_click = false;
        self.clearMovementInputs();
        // Immediate visceral collapse toward the trackbed on impact
        self.camera.cur_pose.pos.y -= 1.05;
        self.camera.cur_pose.pitch = -0.35;
        self.camera.goal_pose = self.camera.cur_pose;
        audio.beep(95.0, 280, 2);
        const line_name: []const u8 = switch (line) {
            .ew => "LINE A EXPRESS",
            .ns => "LINE B LOOP",
            .none => "MAGLEV TRAIN",
        };
        self.showToastFmt("KILLED BY {s} ({d:.0} m/s) • RESETTING IN 5s", .{ line_name, impact_speed });
    }

    fn stepTrainDeath(self: *App, dt: f32) void {
        if (!self.train_death_active) return;
        self.train_death_timer = @max(0.0, self.train_death_timer - dt);
        const cur_sec: u32 = @intFromFloat(@ceil(self.train_death_timer));
        if (cur_sec > 0 and cur_sec < self.train_death_last_sec) {
            self.train_death_last_sec = cur_sec;
            audio.beep(320.0, 45, 0);
        }
        if (self.train_death_timer <= 0.0) {
            self.finishTrainDeathReset();
        }
    }

    fn finishTrainDeathReset(self: *App) void {
        if (!self.train_death_active) return;
        self.train_death_active = false;
        self.train_death_timer = 0.0;
        self.train_death_speed = 0.0;
        self.train_death_line = .none;
        self.subway.resetRiding();
        self.rest_pose = null;
        self.clearMovementInputs();
        if (self.scene) |*sc| {
            self.camera.setFromSpec(sc.camera, true);
            self.applyWalkBounds();
            if (sc.tile_grid) |grid| {
                self.tiles.update(self.io, &self.links, &self.state, grid, self.current_path, self.camera.cur_pose.pos);
            }
        }
        audio.beep(520.0, 75, 0);
        self.showToast("Reset to workspace start position");
    }

    /// External atmospheric pressure (0..1 atm) surrounding the skiff hull.
    /// Zero in open Tau-9 space and depressurized Cargo Bay 02; 1.0 inside Quincy's plasma dome and pressurized hangars.
    fn skiffEnvPressure(self: *const App) f32 {
        if (self.isScene("tau9_space.dfs")) return 0.0;
        if (self.isScene("quincy_hub.dfs")) {
            const u = quincyDomeU(self.skiffAnchorEye());
            return m.clamp((1.02 - u) / 0.08, 0.0, 1.0);
        }
        if (self.inCargoAirlock()) {
            return m.clamp(self.state.getOrDefault("bay_pressure", 1.0), 0.0, 1.0);
        }
        return 1.0;
    }

    fn updateSkiffThrusterAudio(self: *const App) void {
        if (self.paused or self.overlay_open or self.transition != null or !self.inSkiff() or self.camera.active_mode != .vehicle) {
            audio.setThrusters(0.0, 0.0);
            return;
        }
        const gain = vehicle_mod.thrusterAudioGain(self.settings.view == .third_person, self.skiffEnvPressure());
        if (gain <= 0.001) {
            // 3rd-person camera in vacuum / depressurized bay: zero atmosphere, dead silence!
            audio.setThrusters(0.0, 0.0);
            return;
        }
        const main_lvl = self.camera.mainAudioLevel() * gain;
        const strafe_lvl = self.state.getOrDefault("skiff_strafe_burn", 0.0) * 0.42;
        const rcs_lvl = m.clamp(@max(self.camera.rcsTotalLevel(), strafe_lvl), 0.0, 1.0) * gain;
        audio.setThrusters(main_lvl, rcs_lvl);
        if (self.camera.rcs_valve_pop > 0.05) {
            audio.rcsValvePop(self.camera.rcs_valve_pop * gain);
        }
    }

    /// Distance-mapped proximity sonar audio while backing a Dreadnaught toward the robot-arm catch range.
    fn updateBackupSonarAudio(self: *App, dt: f32) void {
        const cdt = m.clamp(dt, 0.001, 0.1);
        self.backup_sonar_pulse = @max(0.0, self.backup_sonar_pulse - cdt * 3.6);
        if (self.paused or self.overlay_open or self.transition != null or !self.inSkiff() or
            self.camera.active_mode != .vehicle or self.camera.cockpit_locked or
            self.camera.craft_class != .dreadnaught)
        {
            self.backup_sonar_timer = 0.0;
            return;
        }
        const bay = self.assignedBayWorldPos() orelse {
            self.backup_sonar_timer = 0.0;
            return;
        };
        const ship_eye = self.skiffAnchorEye();
        const dist = ship_eye.sub(bay.hold_eye).len();
        const reversing = self.camera.throttle < -0.005 or self.camera.airspeed < -0.25 or self.key_q;
        if (dist > 180.0 or (!reversing and dist > 125.0 and !self.shouldShowBackupCam())) {
            self.backup_sonar_timer = 0.0;
            return;
        }

        const aligned = self.camera.hull_fwd.x >= spaceport_mod.DREAD_BACKUP_MIN_FWD_X;
        const dist_to_catch = @max(0.0, dist - spaceport_mod.DREAD_CATCH_RADIUS);
        var interval: f32 = 1.05;
        var freq: f32 = 580.0;
        var dur_ms: c_int = 40;
        var wave: c_int = 1;

        if (!aligned) {
            if (dist > 95.0) {
                self.backup_sonar_timer = 0.0;
                return;
            }
            // Low caution pulse reminding the pilot to turn bow East (+X) and back in stern-first.
            interval = 0.72;
            freq = 330.0;
            dur_ms = 55;
            wave = 0;
        } else if (dist_to_catch <= 0.01) {
            // Inside robot-arm catch envelope! Rapid high lock-ready chime.
            interval = 0.13;
            freq = 1320.0;
            dur_ms = 42;
            wave = 1;
        } else if (dist_to_catch <= 30.0) {
            // Final 30m outside the catch sphere: rapid parking-assist ramp.
            const t = 1.0 - (dist_to_catch / 30.0);
            interval = m.lerp(0.34, 0.14, t);
            freq = m.lerp(860.0, 1180.0, t);
            dur_ms = 34;
            wave = 1;
        } else if (dist_to_catch <= 90.0) {
            // Mid approach: steady rising cadence.
            const t = 1.0 - ((dist_to_catch - 30.0) / 60.0);
            interval = m.lerp(0.84, 0.36, t);
            freq = m.lerp(620.0, 840.0, t);
            dur_ms = 38;
            wave = 1;
        } else {
            interval = 1.08;
            freq = 560.0;
            dur_ms = 42;
            wave = 1;
        }

        self.backup_sonar_timer -= cdt;
        if (self.backup_sonar_timer <= 0.0) {
            audio.beep(freq, dur_ms, wave);
            self.backup_sonar_pulse = 1.0;
            self.backup_sonar_timer = interval;
        }
    }

    fn publishSkiffInstruments(self: *App) void {
        const third_p: f32 = if (self.inSkiff() and self.settings.view == .third_person) 1.0 else 0.0;
        self.state.setRuntime("skiff_third_person", third_p, true) catch {};
        if (!self.inSkiff()) {
            self.state.setRuntime("skiff_reverse", 0.0, true) catch {};
            self.state.setRuntime("skiff_main_jet", 0.0, true) catch {};
            self.state.setRuntime("skiff_retro_jet", 0.0, true) catch {};
            self.state.setRuntime("skiff_rcs_pitch_up", 0.0, true) catch {};
            self.state.setRuntime("skiff_rcs_pitch_dn", 0.0, true) catch {};
            self.state.setRuntime("skiff_rcs_roll_r", 0.0, true) catch {};
            self.state.setRuntime("skiff_rcs_roll_l", 0.0, true) catch {};
            return;
        }
        const att = self.camera.attitude();
        const speed = self.camera.velocity().len();
        const reversing: f32 = if (self.camera.throttle < -0.01 or self.camera.airspeed < -0.25) 1.0 else 0.0;
        self.state.setRuntime("skiff_speed", speed, true) catch {};
        self.state.setRuntime("skiff_speed_norm", m.clamp(@abs(speed) / 48.0, 0.0, 1.0), true) catch {};
        self.state.setRuntime("skiff_throttle", self.camera.throttle, true) catch {};
        self.state.setRuntime("skiff_reverse", reversing, true) catch {};
        self.state.setRuntime("skiff_main_jet", self.camera.main_jet, true) catch {};
        self.state.setRuntime("skiff_retro_jet", self.camera.retro_jet, true) catch {};
        self.state.setRuntime("skiff_rcs_pitch_up", self.camera.rcs_pitch_up, true) catch {};
        self.state.setRuntime("skiff_rcs_pitch_dn", self.camera.rcs_pitch_dn, true) catch {};
        self.state.setRuntime("skiff_rcs_roll_r", self.camera.rcs_roll_r, true) catch {};
        self.state.setRuntime("skiff_rcs_roll_l", self.camera.rcs_roll_l, true) catch {};
        self.state.setRuntime("skiff_pitch_deg", att.pitch_deg, true) catch {};
        self.state.setRuntime("skiff_roll_deg", att.roll_deg, true) catch {};
        self.state.setRuntime("skiff_yaw_deg", att.yaw_deg, true) catch {};

        // 3D ILS flight-director bullseye: (0, 0) means nose is pointed directly at the target beacon.
        const ship = self.skiffAnchorEye();
        const to = self.landingBeacon().sub(ship);
        const dist = @max(to.len(), 0.001);
        const dir = to.scale(1.0 / dist);
        const fwd_dot = dir.dot(self.camera.hull_fwd);
        const right_dot = dir.dot(self.camera.hull_right);
        const up_dot = dir.dot(self.camera.hull_up);
        var bx: f32 = 0.0;
        var by: f32 = 0.0;
        if (fwd_dot > 0.0) {
            bx = m.clamp(right_dot * 1.65, -1.0, 1.0);
            by = m.clamp(up_dot * 1.65, -1.0, 1.0);
            const mag = @sqrt(bx * bx + by * by);
            if (mag > 1.0) {
                bx /= mag;
                by /= mag;
            }
        } else {
            const r_len = @sqrt(right_dot * right_dot + up_dot * up_dot);
            if (r_len > 1e-4) {
                bx = right_dot / r_len;
                by = up_dot / r_len;
            } else {
                bx = 1.0;
                by = 0.0;
            }
        }
        self.state.setRuntime("skiff_beacon_x", bx, true) catch {};
        self.state.setRuntime("skiff_beacon_y", by, true) catch {};
        self.state.setRuntime("skiff_beacon_dist", dist, true) catch {};
    }

    fn renderCameraBasis(self: *const App) cam_mod.CameraBasis {
        if (self.fuel_drone.active) {
            return self.fuel_drone.cameraBasis(self.camera.home.far);
        }
        if (self.inSkiff()) {
            if (self.crash_active or self.settings.view == .third_person) {
                return self.camera.vehicleChaseBasis(self.skiffMaxChaseDist());
            }
            if (self.camera.active_mode == .vehicle) return self.camera.vehicleBasis();
            return cam_mod.poseToBasisFar(self.camera.cur_pose, self.camera.home.far);
        }
        if (self.settings.view == .third_person) {
            if (self.rest_pose) |rest| {
                if (rest.body_pose == .lying) {
                    const eye = rest.feet.add(m.Vec3.init(0.0, 2.15, 2.35));
                    const target = rest.feet.add(m.Vec3.init(0.0, 0.48, -0.45));
                    const chase = cam_mod.Pose.fromLookAt(eye, target, self.camera.cur_pose.fov_deg);
                    return cam_mod.poseToBasisFar(chase, self.camera.home.far);
                }
            }
        }
        const eyes = avatar_mod.renderEye(self.settings, self.camera.cur_pose, false);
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
            const park_x = self.state.getOrDefault("qtp_skiff_park_x", hatch.x);
            const park_y = self.state.getOrDefault("qtp_skiff_park_y", 0.0);
            const park_z = self.state.getOrDefault("qtp_skiff_park_z", hatch.z);
            // The skiff can be parked anywhere on a safe Quincy ground surface.
            return .{
                .eye = m.Vec3.init(park_x, park_y + 1.28, park_z - 0.35),
                .yaw = 0.0,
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
        // Evaluate this in the host bulkhead too. A reload can leave Cargo Bay 02
        // resident with a stale open approach lane while its saved pressure is vacuum.
        const in_cargo = self.inCargoAirlock();
        const station_side = !in_cargo or self.camera.cur_pose.pos.x < 3.20;
        if (self.isScene("bulkhead.dfs") and station_side and self.state.getOrDefault(vehicle_mod.BOARDED_VAR, 0.0) < 0.5) {
            // From the station side, return the airlock to its safe, pressurized
            // resting configuration automatically. The player then uses exactly
            // one Cargo Terminal action to unlock entry.
            if (self.state.getOrDefault("hangar_doors_open", 0.0) >= 0.5) {
                self.state.setEx("hangar_doors_open", 0.0, true) catch {};
            }
            if (self.state.getOrDefault("station_sealed", 0.0) >= 0.5) {
                self.state.setEx("station_sealed", 0.0, true) catch {};
            }
        }
        const pressure = self.state.getOrDefault("bay_pressure", 1.0);
        const sealed = self.state.getOrDefault("station_sealed", 0.0) >= 0.5;
        const exterior = self.state.getOrDefault("hangar_doors_open", 0.0) >= 0.5;
        const pressure_safe = pressure >= 0.85 and !sealed and !exterior;
        const entry_unlocked = self.state.getOrDefault("cargo_bay_entry_unlocked", 0.0) >= 0.5;
        self.state.setRuntime("bay_pressure_safe", if (pressure_safe) 1.0 else 0.0, true) catch {};
        if (!pressure_safe) {
            self.state.setRuntime("cargo_bay_entry_unlocked", 0.0, true) catch {};
        }
        self.state.setRuntime("cargo_bay_entry_closed", if (pressure_safe and entry_unlocked) 0.0 else 1.0, true) catch {};
        self.applyWalkBounds();

        // The host bulkhead is also an airlock context. This must continue
        // repressurizing an unloaded/reloaded bay, otherwise the player has no
        // way to recover from a saved vacuum state.
        const airlock_context = in_cargo or self.isScene("bulkhead.dfs");
        if (!airlock_context) return;
        if (self.isScene("tau9_space.dfs") and self.has_left_bay) return;
        const boarded = self.state.getOrDefault(vehicle_mod.BOARDED_VAR, 0.0) >= 0.5;
        const next = vehicle_mod.stepBayPressure(pressure, vehicle_mod.bayVents(sealed, boarded, exterior), exterior, dt);
        self.state.setRuntime("bay_pressure", next, true) catch {};
        self.state.setRuntime("bay_clear", if (vehicle_mod.bayIsClear(next)) 1.0 else 0.0, true) catch {};

        // Recover an old save that was reloaded while standing in the cargo bay.
        if (!pressure_safe and station_side and !boarded and self.camera.active_mode == .walk) {
            const p = self.camera.cur_pose.pos;
            if (p.x > 1.50 and p.x < 3.65 and p.z > -0.85 and p.z < 0.85) {
                self.camera.seated_ctrl.scoot_offset = m.Vec3.init(
                    2.15 - self.camera.seated_ctrl.seat_anchor.x,
                    0.0,
                    1.25 - self.camera.seated_ctrl.seat_anchor.z,
                );
                self.camera.goal_pose = self.camera.seated_ctrl.currentPose();
                self.showToast("Cargo bay entry locked — returned to the pressurized bulkhead");
            }
        }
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
        if (std.mem.eql(u8, name, "summon_cargo_bay02")) {
            if (pressure < 0.85 or sealed or exterior) {
                self.showToast("Cargo bay entry locked — equalize to breathable pressure first");
                return true;
            }
        }
        if (leaving and boarded) {
            if (self.camera.active_mode == .vehicle) {
                self.showToast("Touch down on Quincy's Apron or Cargo Bay 02 berth before disembarking");
                return true;
            }
            if (self.inCargoAirlock() and !vehicle_mod.mayDisembark(pressure, sealed, exterior)) {
                self.showToast("Cannot disembark — close exterior doors and open station doors to repressurize");
                return true;
            }
        }
        if (std.mem.eql(u8, name, "seal_station") or std.mem.eql(u8, name, "open_hangar")) {
            if (self.isScene("quincy_hub.dfs")) {
                self.showToast("Out of range of DEEP-89 Cargo Bay 02 airlock telemetry");
                return true;
            }
            if (self.isScene("tau9_space.dfs") and self.skiffAnchorEye().len() > 28.0) {
                self.showToast("Out of range of DEEP-89 Cargo Bay 02 airlock telemetry");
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

    /// Keep stitched cockpit/bridge controls welded to the flying Skiff or Dreadnaught's hull attitude & position.
    fn syncCockpitControls(self: *App) void {
        self.live_controls.clearRetainingCapacity();
        const sc = self.activeScene() orelse return;
        if (sc.controls.len == 0) return;
        if (!self.inSkiff()) {
            if (!self.isScene("quincy_hub.dfs")) return;
            self.live_controls.ensureTotalCapacity(self.gpa, sc.controls.len) catch return;
            const park_x = self.state.getOrDefault("qtp_skiff_park_x", 0.0);
            const park_y = self.state.getOrDefault("qtp_skiff_park_y", 0.0);
            const park_z = self.state.getOrDefault("qtp_skiff_park_z", 14.0);
            for (sc.controls) |orig_ctrl| {
                var ctrl = orig_ctrl;
                if (std.mem.eql(u8, ctrl.name, "board_skiff_quincy")) {
                    ctrl.pos = m.Vec3.init(park_x, park_y + 1.35, park_z);
                }
                self.live_controls.appendAssumeCapacity(ctrl);
            }
            return;
        }
        const is_dread = self.camera.craft_class == .dreadnaught;
        const psc_opt = if (is_dread)
            (if (self.dread_scene) |*d| d else null)
        else
            (if (self.pit_scene) |*p| p else null);
        const seat_local = if (is_dread) spaceport_mod.DREAD_SEAT_EYE_LOCAL else spaceport_mod.SKIFF_SEAT_EYE_LOCAL;
        const mount = avatar_mod.craftMount(
            self.skiffAnchorEye(),
            seat_local,
            self.camera.hull_right,
            self.camera.hull_up,
            self.camera.hull_fwd,
        );
        self.live_controls.ensureTotalCapacity(self.gpa, sc.controls.len) catch return;
        for (sc.controls) |orig_ctrl| {
            var ctrl = orig_ctrl;
            if (!is_dread and std.mem.eql(u8, ctrl.scope, "skiff_cockpit")) {
                if (psc_opt) |psc| {
                    if (psc.findControlIdx(ctrl.name)) |pidx| {
                        const orig = psc.controls[pidx];
                        ctrl.pos = mount.transformPoint(orig.pos);
                        if (orig.normal.lenSq() > 0.0001) {
                            ctrl.normal = mount.transformDir(orig.normal).normalize();
                        }
                    } else if (std.mem.eql(u8, ctrl.name, "launch_to_space")) {
                        ctrl.pos = mount.transformPoint(m.Vec3.init(0.0, 1.30, -1.25));
                        ctrl.normal = mount.transformDir(m.Vec3.init(0.0, 0.0, 1.0)).normalize();
                    }
                }
            } else if (is_dread and std.mem.eql(u8, ctrl.scope, "dreadnaught_bridge")) {
                if (psc_opt) |dsc| {
                    if (dsc.findControlIdx(ctrl.name)) |didx| {
                        const orig = dsc.controls[didx];
                        ctrl.pos = mount.transformPoint(orig.pos);
                        if (orig.normal.lenSq() > 0.0001) {
                            ctrl.normal = mount.transformDir(orig.normal).normalize();
                        }
                    }
                }
            }
            self.live_controls.appendAssumeCapacity(ctrl);
        }
    }

    fn activeControls(self: *const App) []const model.ControlDef {
        const sc = self.activeScene() orelse return &.{};
        if (self.live_controls.items.len == sc.controls.len) {
            return self.live_controls.items;
        }
        return sc.controls;
    }

    fn seamlessSwapHost(
        self: *App,
        rel_target: []const u8,
        pos: m.Vec3,
        fwd: m.Vec3,
        right: m.Vec3,
        up: m.Vec3,
        as_seated_cockpit: bool,
        pre_stitch_cargo: bool,
        keep_hangar_smooth: ?f32,
    ) bool {
        const saved_craft = self.camera.craft_class;
        const saved_throttle = self.camera.throttle;
        const saved_rev_hold = self.camera.reverse_hold;
        const saved_airspeed = self.camera.airspeed;
        const saved_head_yaw = self.camera.head_yaw;
        const saved_head_pitch = self.camera.head_pitch;
        const saved_chase_dist = self.camera.chase_dist;
        const saved_speed_mult = self.camera.fly_ctrl.speed_mult;
        const saved_ang_p = self.camera.ang_vel_pitch;
        const saved_ang_r = self.camera.ang_vel_roll;
        const saved_rcs_pu = self.camera.rcs_pitch_up;
        const saved_rcs_pd = self.camera.rcs_pitch_dn;
        const saved_rcs_rr = self.camera.rcs_roll_r;
        const saved_rcs_rl = self.camera.rcs_roll_l;
        const saved_main_jet = self.camera.main_jet;
        const saved_retro_jet = self.camera.retro_jet;

        const resolved = scene_cache.resolveScenePath(self.gpa, self.current_path, rel_target) catch return false;
        defer self.gpa.free(resolved);

        var cache_hit = false;
        if (!self.loadSceneFileInternal(resolved, false, false, &cache_hit)) return false;

        // Restore ephemeral skiff or dreadnaught boarding state cleared by LinkSet.reset()
        if (saved_craft == .dreadnaught) {
            self.state.setRuntime(spaceport_mod.DREAD_BOARDED_VAR, 1.0, true) catch {};
            self.state.setRuntime(vehicle_mod.BOARDED_VAR, 0.0, true) catch {};
            self.prev_boarded = false;
        } else {
            self.state.setRuntime(vehicle_mod.BOARDED_VAR, 1.0, true) catch {};
            self.prev_boarded = true;
        }

        if (pre_stitch_cargo) {
            if (self.links.find("cargo_bay02") != null) {
                _ = self.links.summon("cargo_bay02", &self.state);
            }
            if (self.links.find("deep89_lod") != null) {
                _ = self.links.summon("deep89_lod", &self.state);
            }
        }

        if (self.scene) |*sc| {
            if (sc.tile_grid) |grid| {
                self.tiles.update(self.io, &self.links, &self.state, grid, self.current_path, pos);
            }
        }

        // Synchronously stitch zero/tiny min_load add-ons (cargo_bay02, deep89_lod, skiff_cockpit, nearby city tiles)
        // on frame 0 so dual-loaded geometry never flickers, while longer-travel links (quincy_med = 0.75s) stream live.
        var step_i: usize = 0;
        while (step_i < 8) : (step_i += 1) {
            const sc = &(self.scene orelse break);
            const comp = &(self.compiled orelse break);
            const res = self.links.step(self.io, 0.012, sc, comp, &self.state);
            if (res.stitched) {
                if (self.activeScene()) |asc| {
                    protocol_mod.seedSceneDefaults(asc, &self.state) catch {};
                }
                if (self.activeCompiled()) |ac| {
                    var ok = true;
                    if (self.host_handle) |hh| ok = host.df_host_make_current(hh);
                    if (ok) _ = self.renderer.uploadWorkspaceMesh(ac.vertices, ac.indices);
                }
            }
        }

        if (pre_stitch_cargo) {
            self.state.setRuntime("cargo_bay02_doors", 1.0, true) catch {};
            self.state.setRuntime("deep89_lod_doors", 1.0, true) catch {};
        }
        for (self.links.links.items) |*l| {
            if (l.stage == .ready and std.mem.startsWith(u8, l.name, "tile_")) {
                var kbuf: [128]u8 = undefined;
                if (std.fmt.bufPrint(&kbuf, "{s}_doors", .{l.name})) |k| {
                    self.state.setRuntime(k, 1.0, true) catch {};
                } else |_| {}
            }
        }
        if (keep_hangar_smooth) |hs| {
            for (self.state.entries.items) |*e| {
                if (std.mem.eql(u8, e.name, "hangar_doors_open")) {
                    e.smooth = hs;
                }
            }
        }
        self.applyWalkBounds();

        const cam_spec = self.scene.?.camera;
        self.camera.craft_class = saved_craft;
        self.camera.chase_dist = saved_chase_dist;
        self.camera.fly_ctrl.speed_mult = saved_speed_mult;
        if (as_seated_cockpit) {
            self.camera.home = cam_spec;
            const yaw_deg = std.math.radiansToDegrees(std.math.atan2(-fwd.x, -fwd.z));
            const pitch_deg = std.math.radiansToDegrees(std.math.asin(m.clamp(fwd.y, -1.0, 1.0)));
            self.camera.enterCockpit(pos, yaw_deg, pitch_deg);
            self.camera.craft_class = saved_craft;
        } else {
            self.camera.enterVehicleSeamless(cam_spec, pos, fwd, right, up);
            self.camera.craft_class = saved_craft;
            self.camera.throttle = saved_throttle;
            self.camera.reverse_hold = saved_rev_hold;
            self.camera.airspeed = saved_airspeed;
            self.camera.head_yaw = saved_head_yaw;
            self.camera.head_pitch = saved_head_pitch;
            self.camera.ang_vel_pitch = saved_ang_p;
            self.camera.ang_vel_roll = saved_ang_r;
            self.camera.rcs_pitch_up = saved_rcs_pu;
            self.camera.rcs_pitch_dn = saved_rcs_pd;
            self.camera.rcs_roll_r = saved_rcs_rr;
            self.camera.rcs_roll_l = saved_rcs_rl;
            self.camera.main_jet = saved_main_jet;
            self.camera.retro_jet = saved_retro_jet;
        }
        self.syncCockpitControls();
        return true;
    }

    fn syncSkiffSeating(self: *App) void {
        if (self.camera.craft_class == .dreadnaught and self.state.getOrDefault(spaceport_mod.DREAD_BOARDED_VAR, 0.0) >= 0.5) {
            return;
        }
        const boarded = self.state.getOrDefault(vehicle_mod.BOARDED_VAR, 0.0) >= 0.5;
        defer self.prev_boarded = boarded;

        if (self.isScene("tau9_space.dfs")) return;

        const sealed = self.state.getOrDefault("station_sealed", 0.0) >= 0.5;
        const exterior = self.state.getOrDefault("hangar_doors_open", 0.0) >= 0.5;
        const clear = vehicle_mod.bayIsClear(self.state.getOrDefault("bay_pressure", 1.0));
        const egress = self.inCargoAirlock() and boarded and sealed and exterior and clear;
        const tethered = self.inCargoAirlock() and vehicle_mod.fuelLineConnected(&self.state);

        if (egress and tethered) {
            if (!self.fuel_tether_warned) {
                self.fuel_tether_warned = true;
                self.showToast("Fuel line still connected — pull the nozzle off the port");
            }
            return;
        }
        if (!tethered) self.fuel_tether_warned = false;

        if (egress and self.transition == null) {
            if (!self.camera.cockpit_locked and self.camera.active_mode != .vehicle) {
                if (self.skiffCockpitSeat()) |seat| {
                    self.camera.enterCockpit(seat.eye, seat.yaw, seat.pitch);
                }
            }
            self.camera.setMode(.vehicle);
            self.egress_flight = true;

            // Seamlessly swap from DEEP-89 interior (`bulkhead` / `cargo_bay_02`) to `tau9_space.dfs`
            // right as the exterior doors start sliding open (while both doors enclose the bay -> zero visual seam!).
            // `tau9_space` keeps `cargo_bay_02` + `deep89_lod` stitched at (0,0,0), unloads DEEP-89's interior,
            // and begins streaming `quincy_lod_med` at (135, -22, -520).
            if (self.isScene("bulkhead.dfs") or self.isScene("cargo_bay_02.dfs")) {
                const is_bulk = self.isScene("bulkhead.dfs");
                const cur_p = self.camera.fly_ctrl.pos;
                const sp_pos = if (is_bulk) bulkheadToSpacePoint(cur_p) else cur_p;
                const sp_strafe_velocity = if (is_bulk)
                    bulkheadToSpaceDir(self.camera.strafe_velocity)
                else
                    self.camera.strafe_velocity;
                const sp_fwd = if (is_bulk) bulkheadToSpaceDir(self.camera.hull_fwd) else self.camera.hull_fwd;
                const sp_right = if (is_bulk) bulkheadToSpaceDir(self.camera.hull_right) else self.camera.hull_right;
                const sp_up = if (is_bulk) bulkheadToSpaceDir(self.camera.hull_up) else self.camera.hull_up;
                const hs = self.state.getSmooth("hangar_doors_open");

                if (self.camera.craft_class == .skiff) {
                    self.recordSkiffCheckpoint(.deep89_cargo, m.Vec3.init(8.99, 1.28, 0.0), -90.0);
                }
                self.has_left_bay = false;
                if (self.seamlessSwapHost("tau9_space.dfs", sp_pos, sp_fwd, sp_right, sp_up, false, true, hs)) {
                    self.camera.strafe_velocity = sp_strafe_velocity;
                    self.state.setEx("station_sealed", 1.0, true) catch {};
                    self.state.setEx("hangar_doors_open", 1.0, false) catch {};
                    self.state.setEx(vehicle_mod.FUEL_LINE_VAR, 0.0, true) catch {};
                    self.state.setRuntime("bay_pressure", 0.0, true) catch {};
                    self.state.setRuntime("bay_clear", 1.0, true) catch {};
                    self.showToast("Exterior doors opening — E throttle, hold Q reverse, V chase camera. Fly to Quincy!");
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

        // A boarded skiff can still be actively flying through a seamless
        // Tau-9 -> Quincy handoff. Do not reseat it at the parked apron
        // coordinates while vehicle flight is active.
        if (boarded and !self.camera.cockpit_locked and self.camera.active_mode != .vehicle) {
            if (self.skiffCockpitSeat()) |seat| {
                self.camera.enterCockpit(seat.eye, seat.yaw, seat.pitch);
                if (!self.prev_boarded) {
                    if (self.isScene("quincy_hub.dfs")) {
                        self.showToast("Boarded on Quincy's Apron — hold E to lift off, or V for 3rd-person view");
                    } else {
                        self.showToast("Seated — seal the station doors, then wait for vacuum");
                    }
                }
            }
        } else if (!boarded and self.camera.cockpit_locked) {
            if (self.landed_skiff_pos) |landing_pos| {
                self.camera.exitCockpitToPos(
                    m.Vec3.init(landing_pos.x, landing_pos.y + 1.58, landing_pos.z),
                    self.landed_skiff_floor_y,
                    std.math.radiansToDegrees(self.camera.cur_pose.yaw),
                    -3.0,
                );
                self.landed_skiff_pos = null;
            } else {
                self.camera.exitCockpit();
            }
            self.showToast("Disembarked — free to walk");
        }
    }

    /// Continuous cutscene-free flight state machine across Cargo Bay 02, Tau-9 Space, and Quincy's Trading Post.
    fn stepContinuousFlight(self: *App, gp_rt: f32, dt: f32, previous_vehicle_pos: ?m.Vec3) void {
        if (self.transition != null) return;

        // 1. Tau-9 Local Space (hosts `cargo_bay_02` + `deep89_lod` at (0,0,0) and `quincy_lod_med` at QUINCY_SPACE_POS)
        if (self.isScene("tau9_space.dfs")) {
            const exterior_open = self.state.getOrDefault("hangar_doors_open", 1.0) >= 0.5;
            const doors_smooth = self.state.getSmooth("hangar_doors_open");

            // Seated on Cargo Bay 02 berth inside tau9_space (not held at Quincy Spaceport docks):
            if (self.camera.cockpit_locked) {
                if (self.spaceport.held_dock != null) return;
                if (exterior_open and (self.key_e or gp_rt > 0.25)) {
                    if (self.camera.craft_class == .skiff) {
                        self.recordSkiffCheckpoint(.deep89_cargo, m.Vec3.init(8.99, 1.28, 0.0), -90.0);
                    }
                    self.camera.setMode(.vehicle);
                    self.camera.throttle = 0.25;
                    self.showToast("Berth clamps released — flying outbound");
                    return;
                }
                if (!exterior_open and doors_smooth < 0.06) {
                    // Both exterior hangar doors AND station seal are shut -> seamless zero-pixel swap back to `bulkhead.dfs`!
                    if (self.seamlessSwapHost(
                        "bulkhead.dfs",
                        m.Vec3.init(8.99, 1.28, 0.0),
                        m.Vec3.init(1.0, 0.0, 0.0),
                        m.Vec3.init(0.0, 0.0, 1.0),
                        m.Vec3.init(0.0, 1.0, 0.0),
                        true,
                        true,
                        0.0,
                    )) {
                        self.state.setEx("station_sealed", 1.0, true) catch {};
                        self.state.setEx("hangar_doors_open", 0.0, true) catch {};
                        self.state.setEx(vehicle_mod.FUEL_LINE_VAR, 0.0, true) catch {};
                        self.state.setRuntime("bay_pressure", 0.0, true) catch {};
                        self.state.setRuntime("bay_clear", 1.0, true) catch {};
                        self.has_left_bay = false;
                        self.showToast("Docked in Cargo Bay 02 — Open Station Doors on dash to repressurize & disembark");
                    }
                }
                return;
            }

            if (self.camera.active_mode != .vehicle) return;
            const p = &self.camera.fly_ctrl.pos;

            if (self.camera.craft_class == .skiff) {
                if (self.skiff_ground_bounce_active) {
                    if (p.z > -13.0 and p.z < 2.0 and @abs(p.x) < 20.0 and p.y <= self.skiff_bounce_floor_y + 37.28) {
                        self.camera.strafe_velocity.y -= 9.81 * dt;
                    } else {
                        self.skiff_ground_bounce_active = false;
                    }
                }
                if (self.sweepSkiffGround(previous_vehicle_pos orelse p.*, p.*)) |impact| {
                    const impact_speed = self.camera.velocity().len();
                    const next_damage = vehicle_mod.accumulateImpactDamage(self.skiff_damage, impact_speed);
                    if (vehicle_mod.impactDestroys(impact_speed, next_damage)) {
                        p.* = impact.pos;
                        self.skiff_damage = next_damage;
                        self.state.setRuntime("skiff_hull_damage", self.skiff_damage, true) catch {};
                        self.beginSkiffCrash(impact_speed);
                        return;
                    }

                    const berth_touchdown = impact_speed <= vehicle_mod.SAFE_LANDING_SPEED and
                        self.has_left_bay and impact.pos.z > -7.6 and
                        @abs(self.camera.airspeed) < 2.6 and @abs(self.camera.throttle) < 0.05 and
                        !self.key_e and !self.key_q and gp_rt <= 0.1;
                    if (berth_touchdown) {
                        self.skiff_damage = next_damage;
                        self.skiff_ground_bounce_active = false;
                        self.has_left_bay = false;
                        self.camera.enterCockpit(m.Vec3.init(0.0, 1.28, -5.75), 0.0, -8.0);
                        self.showToast("Magnetic berth locked — close Exterior Doors on dash to dock, or hold E to launch");
                        return;
                    }

                    self.bounceSkiffFromGround(impact.pos, impact.floor_y, impact_speed);
                    return;
                }
            }

            if (p.z < -13.0) self.has_left_bay = true;

            // Cargo Bay 02 interior wall bounds & DEEP-89 exterior armor collision
            const aligned_mouth = @abs(p.x) <= 1.88 and p.y >= 1.05 and p.y <= 3.28 and doors_smooth >= 0.65;
            if (p.z > -11.45 and p.z < 1.0 and @abs(p.x) < 2.85 and p.y > -0.2 and p.y < 4.1) {
                const hull_speed = self.camera.velocity().len();
                const station_wall_impact = p.z > -2.10 and !aligned_mouth;
                const bay_wall_impact = @abs(p.x) > 1.78 or p.y < 1.15 or p.y > 3.18;
                if ((station_wall_impact or bay_wall_impact) and hull_speed >= 16.0) {
                    self.beginSkiffCrash(hull_speed);
                    return;
                }
                p.x = m.clamp(p.x, -1.78, 1.78);
                p.y = m.clamp(p.y, 1.15, 3.18);
                p.z = @min(p.z, -2.10);
                if (doors_smooth < 0.65) {
                    p.z = @max(p.z, -9.85);
                }
                // Closing exterior doors while hovering inside the bay settles skiff onto the berth
                if (!exterior_open) {
                    self.camera.enterCockpit(m.Vec3.init(0.0, 1.28, -5.75), 0.0, -8.0);
                    return;
                }
                // Returning from space and slowing over the berth engages magnetic chocks
                if (self.has_left_bay and p.z > -7.6 and @abs(self.camera.airspeed) < 2.6 and @abs(self.camera.throttle) < 0.05 and !self.key_e and !self.key_q) {
                    self.has_left_bay = false;
                    self.camera.enterCockpit(m.Vec3.init(0.0, 1.28, -5.75), 0.0, -8.0);
                    self.showToast("Magnetic berth locked — Close Exterior Doors on dash to dock, or hold E to launch");
                    return;
                }
            } else if (p.z > -12.3 and p.z < 18.0 and @abs(p.x) < 19.0 and p.y > -9.5 and p.y < 9.5) {
                if (!aligned_mouth and p.z < -8.0) {
                    const hull_speed = self.camera.velocity().len();
                    if (hull_speed >= 16.0) {
                        self.beginSkiffCrash(hull_speed);
                        return;
                    }
                    p.z = @min(p.z, -12.3);
                    if (self.camera.airspeed * self.camera.hull_fwd.z > 0.0) {
                        self.camera.airspeed *= 0.35;
                    }
                }
            }

            // Quincy's Trading Post plasma shield check & seamless dome entry
            const rel_q = p.sub(QUINCY_SPACE_POS);
            const dist_q = rel_q.len();
            const dome_u = quincyDomeU(rel_q);
            if (dist_q < 280.0 and !vehicle_mod.hasClearance(&self.state) and !self.shield_warned) {
                self.shield_warned = true;
                self.showToast("Approaching Quincy's Trading Post — Hail QTP-CONTROL on your right console!");
            } else if (dist_q > 315.0) {
                self.shield_warned = false;
            }

            if (dome_u < 1.02 and rel_q.y > -14.0 and !vehicle_mod.hasClearance(&self.state)) {
                const n_ell = quincyDomeNormal(rel_q);
                p.* = p.add(n_ell.scale((1.03 - dome_u) * 115.0 + 1.2));
                self.camera.airspeed = -@max(@abs(self.camera.airspeed) * 0.35, 3.2);
                self.camera.throttle = 0.0;
                self.showToast("Plasma shield deflected vessel — Hail QTP-CONTROL on your right console!");
                return;
            }

            const dread_east_entry = self.camera.craft_class == .dreadnaught and
                rel_q.x >= 590.0 and rel_q.x <= 835.0 and @abs(rel_q.z) <= 220.0 and rel_q.y >= -15.0 and rel_q.y <= 120.0;
            if ((dome_u < 0.98 or dread_east_entry) and rel_q.y > -16.0 and vehicle_mod.hasClearance(&self.state)) {
                if (self.seamlessSwapHost(
                    "quincy_hub.dfs",
                    rel_q,
                    self.camera.hull_fwd,
                    self.camera.hull_right,
                    self.camera.hull_up,
                    false,
                    false,
                    null,
                )) {
                    if (self.camera.craft_class == .dreadnaught) {
                        if (self.spaceport.ensureAssignedReturnDock()) |dock_idx| {
                            const d = spaceport_mod.dockSpec(dock_idx);
                            self.showToastFmt(
                                "QTP Spaceport Control: Proceed to assigned Bay {d:0>2} ({s} / Lane {s}) — back in stern-first with [Q]!",
                                .{ d.bayNumber(), d.deckLabel(), d.laneLabel() },
                            );
                        } else {
                            self.showToast("Entered Quincy Spaceport East Rim — awaiting clear robotic docking bay.");
                        }
                    } else {
                        self.showToast("Pierced Quincy's plasma dome — descend to Central Apron or East Spaceport Docks!");
                    }
                }
                return;
            }
        }

        // 2. Quincy's Trading Post Hub (live 60-tile city + Subway + 16-Dreadnaught Spaceport)
        if (self.isScene("quincy_hub.dfs")) {
            if (self.camera.cockpit_locked) {
                // Spaceport robotic arms & conveyor cradles manage their own auto-release in `stepSpaceport`.
                if (self.spaceport.held_dock != null or self.camera.craft_class == .dreadnaught) return;
                if (self.key_e or gp_rt > 0.25) {
                    const fuel = self.state.getOrDefault(vehicle_mod.FUEL_VAR, vehicle_mod.START_FUEL);
                    if (fuel <= 0.002) {
                        self.showToast("Tanks dry — Open Tablet (T) -> Bank for an Emergency Fuel Drone, or use Quincy's Fuel Kiosk!");
                    } else {
                        self.recordSkiffCheckpoint(
                            .quincy_ground,
                            self.camera.cur_pose.pos,
                            std.math.radiansToDegrees(self.camera.hull_yaw),
                        );
                        self.camera.setMode(.vehicle);
                        self.camera.throttle = 0.28;
                        self.camera.fly_ctrl.pos.y = @max(self.camera.fly_ctrl.pos.y, 1.45);
                        self.showToast("Liftoff from Quincy's Apron — fly East to the Spaceport Docks or climb back to DEEP-89!");
                    }
                }
                return;
            }

            if (self.camera.active_mode != .vehicle) return;
            const p = &self.camera.fly_ctrl.pos;

            // Keep craft above Quincy's walkable ground, including the enlarged
            // lower Spaceport deck (`x` now reaches the east-rim docks).
            const in_ground_region = p.x > -285.0 and p.x < 765.0 and @abs(p.z) < 225.0;
            if (self.camera.craft_class == .dreadnaught and in_ground_region and p.y < 16.5) {
                p.y = 16.5;
            } else if (self.camera.craft_class == .skiff) {
                if (self.skiff_ground_bounce_active) {
                    const bounce_ceiling = self.skiff_bounce_floor_y + 1.28 + 36.0;
                    if (!in_ground_region or p.y > bounce_ceiling) {
                        // Local gravity ends once the rebound has cleared nearby terrain.
                        self.skiff_ground_bounce_active = false;
                    } else {
                        self.camera.strafe_velocity.y -= 9.81 * dt;
                    }
                }
                if (self.sweepSkiffGround(previous_vehicle_pos orelse p.*, p.*)) |impact| {
                    const impact_velocity = self.camera.velocity();
                    const impact_speed = impact_velocity.len();
                    const next_damage = vehicle_mod.accumulateImpactDamage(self.skiff_damage, impact_speed);
                    if (vehicle_mod.impactDestroys(impact_speed, next_damage)) {
                        p.* = impact.pos;
                        self.skiff_damage = next_damage;
                        self.state.setRuntime("skiff_hull_damage", self.skiff_damage, true) catch {};
                        self.beginSkiffCrash(impact_speed);
                        return;
                    }

                    const inside_shield = quincyDomeU(impact.pos) < 1.0;
                    const controlled_touchdown = impact_speed <= vehicle_mod.SAFE_LANDING_SPEED and
                        @abs(impact_velocity.y) <= vehicle_mod.SAFE_LANDING_SPEED and
                        self.camera.throttle <= 0.06 and !self.key_e and gp_rt <= 0.1;
                    if (inside_shield and controlled_touchdown) {
                        self.skiff_damage = next_damage;
                        self.landSkiff(impact.pos, impact.floor_y);
                        return;
                    }

                    self.bounceSkiffFromGround(impact.pos, impact.floor_y, impact_speed);
                    return;
                }

                if (self.skiffGroundFloor(p.x, p.z, p.y)) |floor_y| {
                    const seat_ground_y = floor_y + 1.28;
                    const clearance = p.y - seat_ground_y;
                    const velocity = self.camera.velocity();
                    const speed = velocity.len();
                    const inside_shield = quincyDomeU(p.*) < 1.0;
                    if (inside_shield and clearance >= -0.02 and clearance <= 0.65 and
                        speed <= vehicle_mod.SAFE_LANDING_SPEED and @abs(velocity.y) <= vehicle_mod.SAFE_LANDING_SPEED and
                        self.camera.throttle <= 0.06 and !self.key_e and gp_rt <= 0.1)
                    {
                        self.landSkiff(p.*, floor_y);
                        return;
                    }
                }
            }

            // Outbound exit through Quincy's plasma dome (or past East Rim Docks) back into Tau-9 Space
            const dome_u = quincyDomeU(p.*);
            const east_max_x: f32 = if (self.camera.craft_class == .dreadnaught) 860.0 else 765.0;
            const in_east_dock_corridor = p.x >= 590.0 and p.x <= east_max_x and @abs(p.z) <= 220.0 and p.y >= -15.0 and p.y <= 125.0;
            if ((!in_east_dock_corridor and dome_u > 1.04) or p.x > east_max_x or p.y < -22.0) {
                const space_pos = p.add(QUINCY_SPACE_POS);
                self.skiff_ground_bounce_active = false;
                self.has_left_bay = true;
                if (self.seamlessSwapHost(
                    "tau9_space.dfs",
                    space_pos,
                    self.camera.hull_fwd,
                    self.camera.hull_right,
                    self.camera.hull_up,
                    false,
                    true,
                    1.0,
                )) {
                    self.state.setEx("station_sealed", 1.0, true) catch {};
                    self.state.setEx("hangar_doors_open", 1.0, true) catch {};
                    self.state.setEx(vehicle_mod.FUEL_LINE_VAR, 0.0, true) catch {};
                    self.state.setRuntime("bay_pressure", 0.0, true) catch {};
                    self.state.setRuntime("bay_clear", 1.0, true) catch {};
                    self.showToast("Entered Tau-9 open space — center NAV bullseye to fly home to DEEP-89 Cargo Bay 02");
                }
                return;
            }
        }
    }

    fn clearMovementInputs(self: *App) void {
        self.drag_button = 0;
        self.key_w = false;
        self.key_a = false;
        self.key_s = false;
        self.key_d = false;
        self.key_q = false;
        self.key_e = false;
        self.key_strafe_up = false;
        self.key_strafe_down = false;
        self.key_strafe_left = false;
        self.key_strafe_right = false;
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
        if (self.camera.craft_class == .dreadnaught and self.inSkiff() and (self.isScene("quincy_hub.dfs") or self.isScene("tau9_space.dfs"))) {
            transition_mod.active_scope = "dreadnaught_bridge";
            return;
        }
        const p = self.camera.cur_pose.pos;
        const boarded = self.state.getOrDefault(vehicle_mod.BOARDED_VAR, 0.0) >= 0.5;
        transition_mod.active_scope = self.links.scopeAt(p.x, p.z, boarded);
    }

    fn currentHoveredControl(self: *const App) ?usize {
        if (self.transition != null or self.overlay_open or self.show_help_modal or self.active_computer_idx != null or self.isTabletFullView() or (!self.pointer_locked and self.tablet.isControllingOs())) return null;
        self.refreshControlScope();
        const ctrls = self.activeControls();
        if (ctrls.len == 0) return null;
        const p = self.probeCoords();
        return transition_mod.findHoveredControl(
            ctrls,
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

    fn persistInventory(self: *App) void {
        self.inventory.saveToDisk(self.io) catch |err| {
            if (self.inventory.inv_path) |ip| {
                std.debug.print("space: warning: could not write inventory '{s}': {s}\n", .{ ip, @errorName(err) });
            }
        };
    }

    fn syncInventoryMesh(self: *App) void {
        if (!self.renderer.initialized or !self.inventory.mesh_dirty) return;
        _ = self.renderer.uploadItemMesh(
            self.inventory.batched_vertices.items,
            self.inventory.batched_indices.items,
        );
        self.inventory.mesh_dirty = false;
    }

    fn setInventoryOpen(self: *App, open: bool) void {
        if (self.inventory_open == open) return;
        self.inventory_open = open;
        if (open) {
            self.clearMovementInputs();
            self.press_ctrl_idx = null;
            self.press_item_idx = null;
            if (self.pointer_locked) {
                _ = host.df_host_set_pointer_lock(self.host_handle, false);
            }
        }
        host.df_host_queue_render(self.host_handle);
    }

    fn currentHoveredWorldItem(self: *const App) ?inventory_mod.HoveredItem {
        if (self.transition != null or self.overlay_open or self.inventory_open or self.show_help_modal or self.active_computer_idx != null or self.isTabletFullView() or (!self.pointer_locked and self.tablet.isControllingOs())) {
            return null;
        }
        const p = self.probeCoords();
        return self.inventory.pickHoveredWorldItem(
            self.renderCameraBasis(),
            self.logical_w,
            self.logical_h,
            self.ui.theme.scale,
            p.x,
            p.y,
        );
    }

    fn shouldPreferWorldItem(self: *const App, hi: inventory_mod.HoveredItem, ctrl_idx_opt: ?usize) bool {
        const cidx = ctrl_idx_opt orelse return true;
        const ctrls = self.activeControls();
        if (cidx >= ctrls.len) return true;
        const cam = self.renderCameraBasis();
        const ctrl_dist = ctrls[cidx].pos.sub(cam.pos).len();
        return hi.hit_by_ray or hi.distance <= ctrl_dist + 0.35;
    }

    fn pickupWorldItem(self: *App, item_idx: usize) void {
        if (item_idx >= self.inventory.items.items.len) return;
        const name_copy = self.gpa.dupe(u8, self.inventory.items.items[item_idx].name) catch return;
        defer self.gpa.free(name_copy);
        if (!self.inventory.pickupItem(item_idx)) return;
        self.persistInventory();
        audio.beep(780.0, 48, 1);
        self.showToastFmt("Picked up {s} — Press I for Pack to equip", .{name_copy});
    }

    fn toggleEquippedItem(self: *App) void {
        const eq_idx = self.inventory.equippedIndex() orelse {
            if (self.inventory.carriedCount() > 0) {
                self.showToast("Nothing equipped — press I to open Pack");
            } else {
                self.showToast("Inventory Pack is empty");
            }
            return;
        };
        self.toggleInventoryItemPower(eq_idx);
    }

    fn toggleInventoryItemPower(self: *App, item_idx: usize) void {
        if (item_idx >= self.inventory.items.items.len) return;
        const res = self.inventory.toggleItemPower(item_idx);
        const it = &self.inventory.items.items[item_idx];
        const pct: u32 = @intFromFloat(@round(m.clamp(it.battery, 0.0, 1.0) * 100.0));
        switch (res) {
            .turned_on => {
                self.persistInventory();
                audio.beep(940.0, 32, 1);
                self.showToastFmt("{s} • ON ({d}%)", .{ it.name, pct });
            },
            .turned_off => {
                self.persistInventory();
                audio.beep(520.0, 32, 1);
                self.showToastFmt("{s} • OFF ({d}%)", .{ it.name, pct });
            },
            .battery_depleted => {
                audio.beep(210.0, 75, 2);
                if (it.rechargeable) {
                    self.showToastFmt("{s} battery depleted (0%)", .{it.name});
                } else {
                    self.showToastFmt("{s} battery depleted (0% — non-rechargeable)", .{it.name});
                }
            },
            .not_powerable => {
                self.showToastFmt("{s} has no power switch", .{it.name});
            },
            .no_equipped => {},
        }
    }

    fn dropInventoryItem(self: *App, item_idx: usize) void {
        if (item_idx >= self.inventory.items.items.len) return;
        const cam = self.renderCameraBasis();
        var flat_fwd = m.Vec3.init(cam.fwd.x, 0.0, cam.fwd.z);
        if (flat_fwd.lenSq() < 1e-4) {
            flat_fwd = m.Vec3.init(0.0, 0.0, -1.0);
        } else {
            flat_fwd = flat_fwd.normalize();
        }
        const raw_drop = cam.pos.add(flat_fwd.scale(0.95));
        var drop_world = raw_drop;
        if (self.camera.active_mode == .walk or self.camera.active_mode == .seated) {
            const cl = self.camera.seated_ctrl.clampWalkableFloor(raw_drop.x, raw_drop.z, self.camera.seated_ctrl.floor_y);
            const surf_y = self.inventory.worldSurfaceHeightAt(cl.x, cl.z, cl.floor_y);
            drop_world = m.Vec3.init(cl.x, surf_y, cl.z);
        } else {
            drop_world.y = @max(self.camera.seated_ctrl.floor_y, cam.pos.y - 1.35);
        }

        const boarded = self.state.getOrDefault(vehicle_mod.BOARDED_VAR, 0.0) >= 0.5;
        const frame = inventory_mod.Inventory.sceneFrameAt(self.current_path, &self.links, drop_world.x, drop_world.z, boarded);
        const inv = frame.mount.inverseRigid();
        const local_pos = inv.transformPoint(drop_world);
        const local_fwd = inv.transformDir(flat_fwd);
        const local_yaw_deg = std.math.radiansToDegrees(std.math.atan2(-local_fwd.x, -local_fwd.z));

        const name_copy = self.gpa.dupe(u8, self.inventory.items.items[item_idx].name) catch return;
        defer self.gpa.free(name_copy);
        if (!self.inventory.dropItem(item_idx, frame.scene_name, local_pos, local_yaw_deg)) return;
        self.persistInventory();
        audio.beep(380.0, 42, 1);
        self.showToastFmt("Dropped {s}", .{name_copy});
    }

    fn dropEquippedItem(self: *App) void {
        const eq_idx = self.inventory.equippedIndex() orelse {
            self.showToast("Nothing equipped to drop (open Pack with I)");
            return;
        };
        self.place_mode = false;
        self.dropInventoryItem(eq_idx);
    }

    fn cancelPlacement(self: *App, announce: bool) void {
        if (!self.place_mode) return;
        self.place_mode = false;
        self.press_place_click = false;
        self.place_target = .{};
        if (announce) {
            audio.beep(420.0, 28, 1);
            self.showToast("Placement cancelled");
        }
    }

    fn beginPlacement(self: *App) void {
        if (self.place_anim.active) return;
        const eq_idx = self.inventory.equippedIndex() orelse {
            self.showToast("Equip an item first (press I for Pack) to place it");
            return;
        };
        const yaw_deg = std.math.radiansToDegrees(self.camera.cur_pose.yaw);
        self.place_yaw_deg = @mod(@round(yaw_deg / 15.0) * 15.0 + 360.0, 360.0);
        self.place_tilt_deg = 0.0;
        self.place_mode = true;
        self.press_ctrl_idx = null;
        self.press_item_idx = null;
        self.press_place_click = false;
        self.updatePlacementTarget();
        audio.beep(660.0, 28, 1);
        self.showToastFmt(
            "Place {s}  •  Scroll rotate • Shift+Scroll tilt • P/Space/Click confirm • Esc cancel",
            .{self.inventory.items.items[eq_idx].name},
        );
    }

    fn updatePlacementTarget(self: *App) void {
        if (!self.place_mode) {
            self.place_target = .{};
            return;
        }
        const eq_idx = self.inventory.equippedIndex() orelse {
            self.place_mode = false;
            self.place_target = .{};
            return;
        };
        const asc = self.activeScene() orelse {
            self.place_target = .{};
            return;
        };
        const acomp = self.activeCompiled() orelse {
            self.place_target = .{};
            return;
        };
        const p = self.probeCoords();
        self.place_target = self.inventory.computeSurfacePlacement(
            eq_idx,
            asc,
            acomp,
            self.frame_state.world_mats.items,
            self.renderCameraBasis(),
            self.logical_w,
            self.logical_h,
            p.x,
            p.y,
            self.place_yaw_deg,
            self.place_tilt_deg,
        );
    }

    fn confirmPlacement(self: *App) void {
        if (!self.place_mode or self.place_anim.active) return;
        self.updatePlacementTarget();
        const eq_idx = self.inventory.equippedIndex() orelse {
            self.place_mode = false;
            return;
        };
        if (!self.place_target.has_hit) {
            audio.beep(210.0, 60, 2);
            self.showToast("Aim at a surface to place item");
            return;
        }
        if (!self.place_target.in_range) {
            audio.beep(210.0, 75, 2);
            self.showToastFmt(
                "Too far to place ({d:.1}m / max {d:.1}m) — move closer",
                .{ self.place_target.distance, inventory_mod.MAX_PLACE_DISTANCE },
            );
            return;
        }

        const cam_basis = self.renderCameraBasis();
        const embarked = self.forceFirstPerson();
        const third_p = self.settings.view == .third_person and !embarked;
        const avatar_w: ?m.Mat4 = if (self.avatar_ready and third_p)
            self.playerBodyWorld()
        else
            null;
        const hand_mat = self.inventory.currentEquippedHandMatrix(
            eq_idx,
            cam_basis,
            avatar_w,
            self.avatar_walk_phase,
            self.avatar_walk_amount,
            third_p,
            self.scene_time,
        );

        const it = &self.inventory.items.items[eq_idx];
        var anim = inventory_mod.PlacementAnim{
            .active = true,
            .item_idx = eq_idx,
            .elapsed = 0.0,
            .duration = inventory_mod.PLACE_ANIM_DURATION,
            .start_pos = hand_mat.cols[3].xyz(),
            .start_rot = hand_mat,
            .end_pos = self.place_target.world_pos,
            .end_rot_deg = self.place_target.world_rot,
            .end_rot = m.Mat4.fromTRS(m.Vec3.zero, self.place_target.world_rot, m.Vec3.one),
            .scale = it.scale,
        };

        // Compute quick character accommodation step so the player steps smoothly into comfortable reach
        if (!self.camera.cockpit_locked and (self.camera.active_mode == .walk or self.camera.active_mode == .seated)) {
            const sc = &self.camera.seated_ctrl;
            const cur_x = sc.seat_anchor.x + sc.scoot_offset.x;
            const cur_z = sc.seat_anchor.z + sc.scoot_offset.z;
            const dx = cur_x - anim.end_pos.x;
            const dz = cur_z - anim.end_pos.z;
            const hdist = std.math.hypot(dx, dz);
            if (hdist > 0.92 or hdist < 0.45) {
                var ux: f32 = 0.0;
                var uz: f32 = 1.0;
                if (hdist > 0.05) {
                    ux = dx / hdist;
                    uz = dz / hdist;
                } else {
                    const flat_back = m.Vec3.init(-cam_basis.fwd.x, 0.0, -cam_basis.fwd.z);
                    if (flat_back.lenSq() > 1e-4) {
                        const nb = flat_back.normalize();
                        ux = nb.x;
                        uz = nb.z;
                    }
                }
                const ideal_x = anim.end_pos.x + ux * 0.85;
                const ideal_z = anim.end_pos.z + uz * 0.85;
                const cl = sc.clampWalkableFloor(ideal_x, ideal_z, sc.floor_y);
                anim.move_char = true;
                anim.char_start_x = cur_x;
                anim.char_start_z = cur_z;
                anim.char_end_x = cl.x;
                anim.char_end_z = cl.z;
            }
        }

        self.place_anim = anim;
        self.place_mode = false;
        self.press_place_click = false;
        audio.beep(760.0, 32, 1);
    }

    fn stepPlacementAnim(self: *App, dt: f32) void {
        if (!self.place_anim.active) return;
        self.place_anim.elapsed += dt;
        const raw = m.clamp(self.place_anim.elapsed / @max(self.place_anim.duration, 0.05), 0.0, 1.0);

        if (self.place_anim.move_char and !self.camera.cockpit_locked and (self.camera.active_mode == .walk or self.camera.active_mode == .seated)) {
            const cu = m.smoothstep(0.0, 0.78, raw);
            const nx = m.lerp(self.place_anim.char_start_x, self.place_anim.char_end_x, cu);
            const nz = m.lerp(self.place_anim.char_start_z, self.place_anim.char_end_z, cu);
            const sc = &self.camera.seated_ctrl;
            const cl = sc.clampWalkableFloor(nx, nz, sc.floor_y);
            sc.scoot_offset.x = cl.x - sc.seat_anchor.x;
            sc.scoot_offset.z = cl.z - sc.seat_anchor.z;
            if (self.isScene("quincy_hub.dfs") or self.isScene("quincy_subway.dfs")) {
                self.subway.enforceContainment(sc);
            }
            self.camera.cur_pose = sc.currentPose();
        }

        if (raw >= 1.0) {
            const item_idx = self.place_anim.item_idx;
            const end_pos = self.place_anim.end_pos;
            const end_rot = self.place_anim.end_rot;
            self.place_anim.active = false;

            if (item_idx < self.inventory.items.items.len) {
                const boarded = self.state.getOrDefault(vehicle_mod.BOARDED_VAR, 0.0) >= 0.5;
                // Resolve room frame from the player's current room first (so placing onto furniture/counters
                // just outside the room's walkable aisle—like Cabin B-02's walnut counter—still saves to cabin.dfs).
                const px = self.camera.cur_pose.pos.x;
                const pz = self.camera.cur_pose.pos.z;
                const frame = inventory_mod.Inventory.sceneFrameAt(self.current_path, &self.links, px, pz, boarded);
                const inv = frame.mount.inverseRigid();
                const local_pos = inv.transformPoint(end_pos);
                const local_rot = inventory_mod.extractEulerDeg(inv.mul(end_rot));

                const name_copy = self.gpa.dupe(u8, self.inventory.items.items[item_idx].name) catch return;
                defer self.gpa.free(name_copy);
                if (self.inventory.placeItem(item_idx, frame.scene_name, local_pos, local_rot)) {
                    self.persistInventory();
                    audio.beep(620.0, 38, 1);
                    self.showToastFmt("Placed {s}", .{name_copy});
                }
            }
        }
    }

    fn handleSpaceportAndSubwayCommands(self: *App) void {
        // Subway station / onboard destination requests
        if (self.state.get("sub_go_guilds") >= 0.5) {
            self.state.set("sub_go_guilds", 0.0) catch {};
            self.subway.ew.requestStop(0, 3);
            self.showToast("QTP Metro Express: West Guilds Station selected");
        }
        if (self.state.get("sub_go_apron") >= 0.5) {
            self.state.set("sub_go_apron", 0.0) catch {};
            self.subway.ew.requestStop(1, 3);
            self.subway.ns.requestStop(1, 2);
            self.showToast("QTP Metro: Central Founder's Apron selected");
        }
        if (self.state.get("sub_go_refinery") >= 0.5) {
            self.state.set("sub_go_refinery", 0.0) catch {};
            self.subway.ew.requestStop(2, 3);
            self.showToast("QTP Metro Express: East Refinery Station selected");
        }
        if (self.state.get("sub_go_spaceport") >= 0.5) {
            self.state.set("sub_go_spaceport", 0.0) catch {};
            self.subway.ew.requestStop(3, 3);
            self.state.setEx("qtp_route", 2.0, true) catch {};
            self.showToast("QTP Metro Express: Dreadnaught Spaceport Terminal selected");
        }
        if (self.state.get("sub_go_citadel") >= 0.5) {
            self.state.set("sub_go_citadel", 0.0) catch {};
            self.subway.ns.requestStop(0, 2);
            self.showToast("QTP Metro Loop: North Citadel Station selected");
        }
        if (self.state.get("sub_go_souk") >= 0.5) {
            self.state.set("sub_go_souk", 0.0) catch {};
            self.subway.ns.requestStop(2, 2);
            self.showToast("QTP Metro Loop: South Grand Souk Station selected");
        }

        // Spaceport Control Tower & Dreadnaught Bridge commands
        if (self.state.get("sp_cmd_ai_launch") >= 0.5) {
            self.state.set("sp_cmd_ai_launch", 0.0) catch {};
            if (self.spaceport.barricade_active) {
                self.showToast("SPACEPORT LOCKDOWN — Clear Crash Barricade before dispatching Dreadnaughts!");
            } else if (self.spaceport.triggerAiDreadnaughtCycle()) {
                self.showToast("Dispatching Dreadnaught TNS Ironclad on Conveyor Lane 2 -> Edge Robotic Arms!");
            } else {
                switch (self.spaceport.dispatch_block) {
                    .barricade => self.showToast("Spaceport dispatch held — clear the crash-defense lockdown first."),
                    .no_clear_dock => self.showToast("TNS Ironclad dispatch blocked — Lane C robot arm is occupied; free it first."),
                    else => self.showToast("Dispatch unavailable — clear the transfer carriage or restore the ready-slot ship first."),
                }
            }
        }
        if (self.state.get("sp_cmd_reset_alarm") >= 0.5) {
            self.state.set("sp_cmd_reset_alarm", 0.0) catch {};
            self.state.set("sp_cmd_barricade_drill", 0.0) catch {};
            self.spaceport.resetBarricade();
            self.showToast("Spaceport Defense: ALL CLEAR — Blast Barricades retracting, Robotic Arms armed for catch");
        }
        const drill_on = self.state.get("sp_cmd_barricade_drill") >= 0.5;
        if (drill_on != self.spaceport.manual_drill) {
            self.spaceport.triggerBarricadeDrill(drill_on);
        }
    }

    fn cabinRestControl(name: []const u8) ?struct { kind: CabinRestKind, var_name: []const u8, toast: []const u8 } {
        if (std.mem.eql(u8, name, "cabin_toilet_sit")) {
            return .{ .kind = .toilet_sit, .var_name = "cabin_toilet_sitting", .toast = "Seated on toilet" };
        }
        if (std.mem.eql(u8, name, "cabin_bed_sit")) {
            return .{ .kind = .bed_sit, .var_name = "cabin_bed_sitting", .toast = "Sitting on the bed" };
        }
        if (std.mem.eql(u8, name, "cabin_bed_lie")) {
            return .{ .kind = .bed_lie, .var_name = "cabin_bed_lying", .toast = "Lying down on the bed" };
        }
        return null;
    }

    fn makeCabinRestPose(kind: CabinRestKind) CabinRestPose {
        return switch (kind) {
            .toilet_sit => .{
                .kind = kind,
                .body_pose = .sitting,
                .feet = m.Vec3.init(-0.70, 0.0, -5.84),
                .body_yaw_deg = 180.0,
                .eye = m.Vec3.init(-0.70, 1.40, -5.84),
                .eye_yaw_deg = 180.0,
                .eye_pitch_deg = -4.0,
            },
            .bed_sit => .{
                .kind = kind,
                .body_pose = .sitting,
                .feet = m.Vec3.init(-0.36, 0.0, -3.12),
                .body_yaw_deg = 90.0,
                .eye = m.Vec3.init(-0.41, 1.40, -3.12),
                .eye_yaw_deg = 90.0,
                .eye_pitch_deg = -4.0,
            },
            .bed_lie => .{
                .kind = kind,
                .body_pose = .lying,
                .feet = m.Vec3.init(-0.70, 0.62, -2.16),
                .body_yaw_deg = 180.0,
                .eye = m.Vec3.init(-0.70, 0.75, -3.56),
                .eye_yaw_deg = 180.0,
                .eye_pitch_deg = 66.0,
            },
        };
    }

    fn transformCabinRestPose(self: *const App, local: CabinRestPose) CabinRestPose {
        const idx = self.links.find("cabin_b02") orelse return local;
        const link = &self.links.links.items[idx];
        if (link.stage != .ready or link.resident) return local;

        const xf = link.world;
        const origin = xf.transformPoint(m.Vec3.zero);
        const transformDirection = struct {
            fn apply(world: m.Mat4, base: m.Vec3, direction: m.Vec3) m.Vec3 {
                return world.transformPoint(direction).sub(base).normalize();
            }
        }.apply;
        const local_body_forward = m.Vec3.init(
            -@sin(std.math.degreesToRadians(local.body_yaw_deg)),
            0.0,
            -@cos(std.math.degreesToRadians(local.body_yaw_deg)),
        );
        const body_forward = transformDirection(xf, origin, local_body_forward);
        const local_eye_forward = cam_mod.lookForward(
            std.math.degreesToRadians(local.eye_yaw_deg),
            std.math.degreesToRadians(local.eye_pitch_deg),
        );
        const eye_forward = transformDirection(xf, origin, local_eye_forward);

        var result = local;
        result.feet = xf.transformPoint(local.feet);
        result.eye = xf.transformPoint(local.eye);
        result.body_yaw_deg = std.math.radiansToDegrees(std.math.atan2(-body_forward.x, -body_forward.z));
        result.eye_yaw_deg = std.math.radiansToDegrees(std.math.atan2(-eye_forward.x, -eye_forward.z));
        result.eye_pitch_deg = std.math.radiansToDegrees(std.math.asin(m.clamp(eye_forward.y, -0.99, 0.99)));
        return result;
    }

    fn enterCabinRestPose(self: *App, pose: CabinRestPose) void {
        if (self.saved_rest_controller == null) {
            self.saved_rest_controller = self.camera.seated_ctrl;
            self.saved_rest_mode = self.camera.active_mode;
        }
        self.rest_pose = pose;
        self.camera.seated_ctrl.seat_anchor = pose.eye;
        self.camera.seated_ctrl.scoot_offset = m.Vec3.zero;
        self.camera.seated_ctrl.floor_y = 0.0;
        self.camera.seated_ctrl.yaw = std.math.degreesToRadians(pose.eye_yaw_deg);
        self.camera.seated_ctrl.pitch = std.math.degreesToRadians(pose.eye_pitch_deg);
        self.camera.seated_ctrl.lean = 0.0;
        self.camera.seated_ctrl.walk_speed = 0.0;
        self.camera.seated_ctrl.has_bounds = false;
        self.camera.seated_ctrl.resetFallState();
        self.camera.goal_pose = self.camera.seated_ctrl.currentPose();
        self.camera.cur_pose = self.camera.goal_pose;
    }

    fn leaveCabinRestPose(self: *App) void {
        self.rest_pose = null;
        if (self.saved_rest_controller) |ctrl| {
            self.camera.seated_ctrl = ctrl;
            self.camera.active_mode = self.saved_rest_mode orelse self.camera.primaryGroundedMode();
            self.camera.goal_pose = self.camera.seated_ctrl.currentPose();
        }
        self.saved_rest_controller = null;
        self.saved_rest_mode = null;
        self.state.setRuntime("cabin_toilet_sitting", 0.0, true) catch {};
        self.state.setRuntime("cabin_bed_sitting", 0.0, true) catch {};
        self.state.setRuntime("cabin_bed_lying", 0.0, true) catch {};
    }

    fn handleCabinRestControl(self: *App, control_name: []const u8, toggled_on: bool) bool {
        const rest = cabinRestControl(control_name) orelse return false;
        if (toggled_on) {
            self.state.setRuntime("cabin_toilet_sitting", 0.0, true) catch {};
            self.state.setRuntime("cabin_bed_sitting", 0.0, true) catch {};
            self.state.setRuntime("cabin_bed_lying", 0.0, true) catch {};
            self.state.setRuntime(rest.var_name, 1.0, true) catch {};
            self.enterCabinRestPose(self.transformCabinRestPose(makeCabinRestPose(rest.kind)));
            audio.beep(820.0, 30, 1);
            self.showToast(rest.toast);
        } else if (self.rest_pose) |active| {
            if (active.kind == rest.kind) {
                self.leaveCabinRestPose();
                audio.beep(640.0, 28, 1);
                self.showToast("Standing up");
            }
        }
        return true;
    }

    fn triggerControlIndex(self: *App, ctrl_idx: usize) void {
        if (self.transition != null) return;
        const sc = self.activeScene() orelse return;
        if (self.airlockBlocks(ctrl_idx)) return;
        if (ctrl_idx < sc.controls.len) {
            const cname = sc.controls[ctrl_idx].name;
            const cartridge_slot: ?u8 = if (std.mem.eql(u8, cname, "board_dreadnaught_l1"))
                4
            else if (std.mem.eql(u8, cname, "board_dreadnaught_u2"))
                14
            else if (std.mem.startsWith(u8, cname, "board_dreadnaught_slot_"))
                std.fmt.parseInt(u8, cname["board_dreadnaught_slot_".len..], 10) catch 0
            else
                null;
            if (cartridge_slot) |slot_id| {
                const bay_eye = self.spaceport.boardCartridgeShip(slot_id) orelse {
                    self.showToastFmt("Cartridge slot {d} is empty, already in transfer, or unavailable.", .{slot_id});
                    return;
                };
                self.camera.craft_class = .dreadnaught;
                self.camera.chase_dist = 96.0;
                self.state.setRuntime(spaceport_mod.DREAD_BOARDED_VAR, 1.0, true) catch {};
                self.state.setRuntime(vehicle_mod.BOARDED_VAR, 0.0, true) catch {};
                self.camera.enterCockpit(bay_eye, -90.0, -4.0);
                self.camera.craft_class = .dreadnaught;
                audio.beep(880.0, 60, 1);
                if (slot_id == spaceport_mod.SCHEDULED_SHIP_SLOT) {
                    const eta = @as(u32, @intFromFloat(@max(self.spaceport.next_departure_sec, 0.0)));
                    self.showToastFmt("Aboard TNS Ironclad • Berth 06 — scheduled roll-out in {d}m {d}s; stay aboard for the call.", .{ eta / 60, eta % 60 });
                } else {
                    self.showToastFmt("Aboard cartridge ship {d}/16 — press E at the bridge telegraph to dispatch to a clear robot arm.", .{slot_id});
                }
                return;
            }
            if (std.mem.eql(u8, cname, "disembark_dreadnaught")) {
                if (self.spaceport.disembarkDreadnaught()) |g| {
                    self.state.setRuntime(spaceport_mod.DREAD_BOARDED_VAR, 0.0, true) catch {};
                    self.camera.exitCockpitToPos(g.gantry_eye, g.floor_y, g.yaw_deg, -4.0);
                    audio.beep(640.0, 50, 2);
                    self.showToast("Stepped out onto Warehouse Boarding Gantry");
                } else {
                    self.showToast("Must be berthed stationary inside a Warehouse Staging Bay to disembark!");
                }
                return;
            }
            if (std.mem.eql(u8, cname, "engage_conveyor_launch")) {
                if (self.spaceport.barricade_active) {
                    self.showToast("Crash Barricade Active — Clear Spaceport Alert before rolling out!");
                } else if (self.spaceport.startConveyorOutbound()) {
                    audio.beep(820.0, 55, 1);
                    self.showToast("Cartridge transfer engaged — clearing any blocking hull before rolling to a free robot arm.");
                } else {
                    switch (self.spaceport.dispatch_block) {
                        .barricade => self.showToast("Transfer blocked — crash barricade active; reset the spaceport alarm first."),
                        .not_boarded => self.showToast("Transfer unavailable — board a stored cartridge ship first."),
                        .no_clear_dock => self.showToast("BLOCKED — every robot arm on this deck is occupied; clear an arm before dispatch."),
                        .need_two_clear_docks => self.showToast("BLOCKED — this deep-slot ship needs two clear arms: one for its blocker and one for the requested hull."),
                        .no_return_slot => self.showToast("BLOCKED — no empty cartridge position can accept this ship."),
                        .transfer_busy => self.showToast("Transfer blocked — the cartridge or cross-transfer carriage is already moving."),
                        .none => self.showToast("Already at an Edge Dock or in flight — apply thrust to depart."),
                    }
                }
                return;
            }
            if (std.mem.eql(u8, cname, "retract_conveyor_berth")) {
                if (self.spaceport.held_dock) |d_idx| {
                    if (!self.spaceport.in_warehouse_bay) {
                        if (self.isScene("tau9_space.dfs")) {
                            const d = spaceport_mod.dockSpec(d_idx);
                            const q_pos = d.holdEye(self.camera.craft_class);
                            _ = self.seamlessSwapHost(
                                "quincy_hub.dfs",
                                q_pos,
                                m.Vec3.init(1.0, 0.0, 0.0),
                                m.Vec3.init(0.0, 0.0, 1.0),
                                m.Vec3.init(0.0, 1.0, 0.0),
                                true,
                                false,
                                null,
                            );
                        }
                        if (self.spaceport.startConveyorInbound()) {
                            audio.beep(720.0, 55, 1);
                            self.showToast("Return transfer engaged — routing the Dreadnaught into an empty cartridge position.");
                        } else {
                            switch (self.spaceport.dispatch_block) {
                                .no_return_slot => self.showToast("BLOCKED — no empty cartridge slot has a clear path for this ship."),
                                .barricade => self.showToast("Return blocked — crash barricade active; reset the spaceport alarm first."),
                                else => self.showToast("Return transfer unavailable — verify the ship is held by a robot arm."),
                            }
                        }
                        return;
                    }
                }
                self.showToast("Approach East Rim Dock slowly for Robotic Arm Auto-Catch before retracting conveyor!");
                return;
            }
            if (std.mem.eql(u8, cname, "hail_spaceport_clear")) {
                vehicle_mod.setClearance(&self.state, true);
                self.spaceport.resetBarricade();
                self.state.set("sp_cmd_barricade_drill", 0.0) catch {};
                audio.beep(980.0, 65, 1);
                self.showToast("QTP-SPACEPORT: Barricades retracted & clearance granted — approach Edge Docks <= 8 m/s for Auto-Catch");
                return;
            }
        }
        if (ctrl_idx < sc.controls.len and std.mem.eql(u8, sc.controls[ctrl_idx].name, "launch_to_space")) {
            if (self.state.isSatisfied(sc.controls[ctrl_idx].requires)) {
                const fuel = self.state.getOrDefault(vehicle_mod.FUEL_VAR, vehicle_mod.START_FUEL);
                if (fuel <= 0.002) {
                    self.showToast("Tanks dry — refuel before launching!");
                    return;
                }
                if (self.isScene("quincy_hub.dfs")) {
                    self.recordSkiffCheckpoint(
                        .quincy_ground,
                        self.camera.cur_pose.pos,
                        std.math.radiansToDegrees(self.camera.hull_yaw),
                    );
                } else if (self.isScene("bulkhead.dfs") or self.isScene("cargo_bay_02.dfs")) {
                    self.recordSkiffCheckpoint(.deep89_cargo, m.Vec3.init(8.99, 1.28, 0.0), -90.0);
                }
                audio.beep(920.0, 28, 2);
                self.camera.setMode(.vehicle);
                self.camera.throttle = 0.30;
                if (self.isScene("quincy_hub.dfs")) {
                    self.camera.fly_ctrl.pos.y = @max(self.camera.fly_ctrl.pos.y, 1.48);
                    self.showToast("Liftoff from Quincy's Apron — climb through the plasma dome to fly back to DEEP-89!");
                } else {
                    self.showToast("Thrusters engaged — fly straight out Cargo Bay 02's open hangar mouth!");
                }
                return;
            }
        }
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
                if (at.state_changed and self.handleCabinRestControl(sc.controls[ctrl_idx].name, at.toggled_on)) return;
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
                self.handleSpaceportAndSubwayCommands();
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
        self.handleSpaceportAndSubwayCommands();
        if (act_idx < sc.computers[comp_idx].actions.len) {
            const toggled = sc.computers[comp_idx].actions[act_idx].toggle_var;
            if (eff.state_changed and std.mem.eql(u8, toggled, "station_sealed")) {
                const shut = self.state.get("station_sealed") >= 0.5;
                self.showToast(if (shut)
                    "Station doors sealed — the bay stays breathable until you board"
                else
                    "Station doors open to the main station");
            } else if (eff.state_changed and std.mem.eql(u8, toggled, vehicle_mod.FUEL_LINE_VAR)) {
                const plugged = vehicle_mod.fuelLineConnected(&self.state);
                self.showToast(if (plugged)
                    "Fuel line connected to the skiff port"
                else
                    "Fuel line disconnected — clear to launch once the bay is open");
            } else if (eff.toast.len > 0) {
                self.showToast(eff.toast);
            }
        } else if (eff.toast.len > 0) {
            self.showToast(eff.toast);
        }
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
        // The corridor pad is the way back in. Sealing from the bay console must not
        // leave the cargo door shut with the only switch on the far side of it.
        const unseal_cargo = std.mem.eql(u8, addon_name, "cargo_bay02") and self.state.getOrDefault("station_sealed", 0.0) >= 0.5;
        if (unseal_cargo) {
            self.state.set("station_sealed", 0.0) catch {};
            self.persistSave();
        }
        const result = self.links.summon(addon_name, &self.state);
        if (std.mem.eql(u8, addon_name, "deck_a")) {
            switch (result) {
                .started, .loading => {
                    // Keep the car docked at B until the destination actually arrives.
                    addon_mod.publishCurrentLinkGroup(&self.state, &.{ "deck_a", "deck_b" }, "deck_b");
                    self.lift_deck_a_pending = true;
                    self.lift_deck_a_queued = result == .loading and self.links.stageOf("deck_a") == .idle;
                },
                .ready => {
                    addon_mod.publishCurrentLinkGroup(&self.state, &.{ "deck_a", "deck_b" }, "deck_a");
                    self.lift_deck_a_pending = false;
                    self.lift_deck_a_queued = false;
                },
                else => {
                    addon_mod.publishCurrentLinkGroup(&self.state, &.{ "deck_a", "deck_b" }, "deck_b");
                    self.lift_deck_a_pending = false;
                    self.lift_deck_a_queued = false;
                },
            }
        } else if (std.mem.eql(u8, addon_name, "deck_b")) {
            // Deck B is the resident landing. Returning to it removes Deck A's
            // stitched landing and cancels an in-flight Deck A load.
            self.links.dropLink("deck_a", &self.state);
            addon_mod.publishCurrentLinkGroup(&self.state, &.{ "deck_a", "deck_b" }, "deck_b");
            self.lift_deck_a_pending = false;
            self.lift_deck_a_queued = false;
        }
        switch (result) {
            .unknown => self.showToastFmt("No add-on link '{s}' declared in this scene", .{addon_name}),
            .started => {
                audio.beep(660.0, 36, 2);
                self.showToastFmt("{s} summoned — loading…", .{label});
            },
            .loading => {
                if (std.mem.eql(u8, addon_name, "deck_a") and self.links.stageOf("deck_a") == .idle) {
                    self.showToast("Deck A is being cleared from the landing — it will reload next");
                } else {
                    self.showToastFmt("{s} is already on its way", .{label});
                }
            },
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

        if (self.lift_deck_a_queued and self.links.stageOf("deck_a") == .idle) {
            switch (self.links.summon("deck_a", &self.state)) {
                .started => self.lift_deck_a_queued = false,
                .loading => {},
                else => {
                    addon_mod.publishCurrentLinkGroup(&self.state, &.{ "deck_a", "deck_b" }, "deck_b");
                    self.lift_deck_a_pending = false;
                    self.lift_deck_a_queued = false;
                },
            }
        } else if (self.lift_deck_a_queued and self.links.stageOf("deck_a") != .idle) {
            self.lift_deck_a_queued = false;
        }
        if (self.lift_deck_a_pending and !self.lift_deck_a_queued) {
            switch (self.links.stageOf("deck_a") orelse .idle) {
                .ready => {
                    addon_mod.publishCurrentLinkGroup(&self.state, &.{ "deck_a", "deck_b" }, "deck_a");
                    self.lift_deck_a_pending = false;
                },
                .idle, .failed => {
                    addon_mod.publishCurrentLinkGroup(&self.state, &.{ "deck_a", "deck_b" }, "deck_b");
                    self.lift_deck_a_pending = false;
                },
                .loading => {},
            }
        }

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

    /// Extra walkable floor = the scene's own `.walkable` rects + moving subway cars + stitched add-ons whose doors are open.
    fn applyWalkBounds(self: *App) void {
        var rects: [cam_mod.MAX_EXTRA_BOUNDS]cam_mod.WalkBounds = undefined;
        var n: usize = 0;
        if (self.scene) |*sc| {
            for (sc.walkable) |r| {
                if (n >= rects.len) break;
                rects[n] = .{
                    .min_x = r.min_x,
                    .max_x = r.max_x,
                    .min_z = r.min_z,
                    .max_z = r.max_z,
                    .y0 = r.y0,
                    .y1 = r.y1,
                    .ramp_axis = r.ramp_axis,
                };
                n += 1;
            }
        }
        for (self.subway_dyn_rects[0..self.subway_dyn_count]) |sr| {
            if (n >= rects.len) break;
            rects[n] = sr;
            n += 1;
        }
        n += self.links.walkRects(&self.state, rects[n..]);
        self.camera.setExtraBounds(rects[0..n]);
    }

    fn inSubwayCar(self: *const App) bool {
        return (self.isScene("quincy_hub.dfs") or self.isScene("quincy_subway.dfs")) and self.subway.isRiding();
    }

    fn stepSubwayAndSpaceport(self: *App, cin: *const CameraInput, dt: f32) void {
        if (self.paused or self.transition != null) return;

        // 1. Subterranean Maglev Subway (`quincy_hub.dfs` or standalone `quincy_subway.dfs`)
        if (self.isScene("quincy_hub.dfs") or self.isScene("quincy_subway.dfs")) {
            // Use the player's true foot XZ rather than `cur_pose.pos` (which includes neck/lean offset).
            const sc = &self.camera.seated_ctrl;
            const foot_pos = m.Vec3.init(sc.seat_anchor.x + sc.scoot_offset.x, sc.seat_anchor.y, sc.seat_anchor.z + sc.scoot_offset.z);
            const sub_res = self.subway.step(foot_pos, sc.floor_y, dt);
            self.subway_dyn_rects = sub_res.rects;
            self.subway_dyn_count = sub_res.rect_count;
            if (!self.train_death_active and !self.camera.cockpit_locked and (self.camera.active_mode == .walk or self.camera.active_mode == .seated)) {
                if (sub_res.hit_by_train != .none) {
                    self.beginTrainDeath(sub_res.hit_by_train, sub_res.hit_speed);
                } else if (@abs(sub_res.carry_dx) > 1e-6 or @abs(sub_res.carry_dz) > 1e-6) {
                    self.camera.seated_ctrl.scoot_offset.x += sub_res.carry_dx;
                    self.camera.seated_ctrl.scoot_offset.z += sub_res.carry_dz;
                }
            }
            self.applyWalkBounds();
            self.subway.publishRuntime(&self.state);
        } else {
            self.subway_dyn_count = 0;
            self.subway.resetRiding();
        }

        // 2. Renn Heavy Spaceport Conveyors, Robotic Launch/Catch Arms & Crash Barricade Defense
        const is_qtp = self.isScene("quincy_hub.dfs");
        const is_tau9 = self.isScene("tau9_space.dfs");
        if (!is_qtp and !is_tau9) return;

        var sample_opt: ?spaceport_mod.ApproachSample = null;
        if (self.inSkiff()) {
            const raw_pos = self.skiffAnchorEye();
            const pos_qtp = if (is_tau9) raw_pos.sub(QUINCY_SPACE_POS) else raw_pos;
            sample_opt = .{
                .pos_qtp = pos_qtp,
                .fwd = self.camera.hull_fwd,
                .airspeed = self.camera.airspeed,
                .throttle = self.camera.throttle,
                .ang_vel_pitch = self.camera.ang_vel_pitch,
                .ang_vel_roll = self.camera.ang_vel_roll,
                .move_fwd = cin.move_fwd,
                .move_right = cin.move_right,
                .move_up = cin.move_up,
                .boost = cin.boost,
                .craft = self.camera.craft_class,
            };
        }

        const out = self.spaceport.step(sample_opt, dt);
        self.spaceport.publishRuntime(&self.state);

        if (out.action == .crash_rejected and self.camera.craft_class == .skiff) {
            const impact_speed = self.camera.velocity().len();
            if (impact_speed >= 16.0) {
                self.beginSkiffCrash(impact_speed);
                return;
            }
        }
        if (out.action == .all_docks_busy) {
            self.showToast("NO CLEAR ARM — all robotic docks are occupied; hold outside the green approach lanes and wait.");
            return;
        }

        if (out.action == .auto_released) {
            const saved_craft = self.camera.craft_class;
            audio.beep(1040.0, 70, 2);
            self.camera.setMode(.vehicle);
            self.camera.craft_class = saved_craft;
            self.backup_cam_override = .auto;
            if (out.override_airspeed) |as| self.camera.airspeed = as;
            if (out.override_throttle) |th| self.camera.throttle = th;
            if (saved_craft == .dreadnaught) {
                if (self.spaceport.assigned_return_dock) |dock_idx| {
                    const d = spaceport_mod.dockSpec(dock_idx);
                    self.showToastFmt(
                        "Launched from East Rim! Return assigned to Bay {d:0>2} ({s} / Lane {s}) — back in stern-first with [Q].",
                        .{ d.bayNumber(), d.deckLabel(), d.laneLabel() },
                    );
                    return;
                }
            }
            self.showToast("Robotic Launch Arms auto-released — clear of East Rim Dock!");
            return;
        }

        if (out.override_pos_qtp) |pq| {
            const host_pos = if (is_tau9) pq.add(QUINCY_SPACE_POS) else pq;
            const saved_craft = self.camera.craft_class;
            switch (out.action) {
                .wrong_bay_rejected => {
                    audio.beep(240.0, 120, 0);
                    audio.beep(180.0, 160, 0);
                    self.camera.fly_ctrl.pos = host_pos;
                    if (out.override_airspeed) |as| self.camera.airspeed = as;
                    self.camera.throttle = 0.0;
                    self.camera.strafe_velocity = m.Vec3.zero;
                    const bad_bay = spaceport_mod.dockSpec(out.dock_idx);
                    if (self.spaceport.assigned_return_dock) |good_idx| {
                        const good_bay = spaceport_mod.dockSpec(good_idx);
                        self.showToastFmt(
                            "LANDING REJECTED — Bay {d:0>2} closed to you! Back into assigned Bay {d:0>2} ({s} / Lane {s}).",
                            .{ bad_bay.bayNumber(), good_bay.bayNumber(), good_bay.deckLabel(), good_bay.laneLabel() },
                        );
                    } else {
                        self.showToastFmt("LANDING REJECTED — Bay {d:0>2} is not your assigned bay!", .{bad_bay.bayNumber()});
                    }
                },
                .nose_in_rejected => {
                    audio.beep(260.0, 110, 0);
                    audio.beep(195.0, 170, 0);
                    self.camera.fly_ctrl.pos = host_pos;
                    if (out.override_airspeed) |as| self.camera.airspeed = as;
                    self.camera.throttle = 0.0;
                    self.camera.strafe_velocity = m.Vec3.zero;
                    const bay = spaceport_mod.dockSpec(out.dock_idx);
                    self.showToastFmt(
                        "LANDING REJECTED — Cannot 180 in Bay {d:0>2}! Point bow East (+X) and back in stern-first with [Q] using Rear Cam [B].",
                        .{bay.bayNumber()},
                    );
                },
                .crash_rejected => {
                    audio.beep(220.0, 140, 0);
                    audio.beep(175.0, 190, 0);
                    self.camera.fly_ctrl.pos = host_pos;
                    if (out.override_fwd) |nf| {
                        const nr = nf.cross(m.Vec3.up).normalize();
                        const nu = nr.cross(nf).normalize();
                        self.camera.hull_fwd = nf;
                        self.camera.hull_right = nr;
                        self.camera.hull_up = nu;
                    }
                    if (out.override_airspeed) |as| self.camera.airspeed = as;
                    self.camera.throttle = 0.0;
                    self.camera.strafe_velocity = m.Vec3.zero;
                    self.camera.ang_vel_pitch = 0.0;
                    self.camera.ang_vel_roll = 0.0;
                    self.showToast("SPACEPORT DEFENSE: CRASH VECTOR SUSPECTED — SYSTEM BARRICADED & VESSEL REJECTED!");
                },
                .capture_started => {
                    audio.beep(880.0, 75, 1);
                    audio.beep(1180.0, 110, 1);
                    self.camera.fly_ctrl.pos = host_pos;
                    if (out.override_fwd) |nf| {
                        const forward = nf.normalize();
                        const right = forward.cross(m.Vec3.up).normalize();
                        const up = right.cross(forward).normalize();
                        self.camera.hull_fwd = forward;
                        self.camera.hull_right = right;
                        self.camera.hull_up = up;
                    }
                    if (out.override_airspeed) |speed| self.camera.airspeed = speed;
                    self.camera.throttle = 0.0;
                    self.camera.strafe_velocity = m.Vec3.zero;
                    self.settings.view = .third_person;
                    if (saved_craft == .dreadnaught) {
                        self.camera.chase_dist = 160.0;
                        self.showToastFmt(
                            "Grapple sequence started — {d:.0}s planned for braking, alignment and arm lock. Press V for bridge view.",
                            .{self.spaceport.capture_duration_sec},
                        );
                    } else {
                        self.camera.chase_dist = 14.5;
                        self.showToastFmt(
                            "Robot arms are stopping and aligning the skiff — capture sequence {d:.0}s. Press V for cockpit view.",
                            .{self.spaceport.capture_duration_sec},
                        );
                    }
                },
                .auto_caught => {
                    audio.beep(880.0, 80, 1);
                    audio.beep(1120.0, 120, 1);
                    self.camera.enterCockpit(host_pos, -90.0, -4.0);
                    self.camera.craft_class = saved_craft;
                    if (saved_craft == .dreadnaught) {
                        self.settings.view = .third_person;
                        self.camera.chase_dist = 160.0;
                        self.showToast("Dreadnaught captured — chase view pulled back to show the hull and grapples. Press V for bridge view.");
                    } else {
                        self.showToast("Robotic arms finished the catch — thrust (E) to release, or return to the cartridge.");
                    }
                },
                .conveyor_reached_dock => {
                    audio.beep(980.0, 95, 1);
                    self.camera.enterCockpit(host_pos, -90.0, -3.0);
                    self.camera.craft_class = saved_craft;
                    if (saved_craft == .dreadnaught) {
                        self.settings.view = .third_person;
                        self.camera.chase_dist = 160.0;
                        self.showToast("At the robot arm — chase view shows the captured hull. Press V to return to the bridge.");
                    } else {
                        self.showToast("Conveyor reached Edge-of-City Dock — Robotic Arms holding ship! Thrust (E) to launch!");
                    }
                },
                .conveyor_parked_in_bay => {
                    audio.beep(740.0, 95, 2);
                    self.camera.enterCockpit(host_pos, -90.0, -4.0);
                    self.camera.craft_class = saved_craft;
                    self.showToast("Berthed inside Spaceport Megawarehouse — Disembark onto gantry or press E to roll out!");
                },
                else => {
                    // Riding conveyor or resting in dock cradle: move anchor without snapping pilot's head gaze!
                    if (out.override_fwd) |nf| {
                        const forward = nf.normalize();
                        const right = forward.cross(m.Vec3.up).normalize();
                        const up = right.cross(forward).normalize();
                        self.camera.hull_fwd = forward;
                        self.camera.hull_right = right;
                        self.camera.hull_up = up;
                    }
                    if (out.override_airspeed) |speed| self.camera.airspeed = speed;
                    if (out.override_throttle) |throttle| self.camera.throttle = throttle;
                    if (self.camera.cockpit_locked) {
                        self.camera.seated_ctrl.seat_anchor = host_pos;
                        self.camera.seated_ctrl.bounds_min_x = host_pos.x - 0.08;
                        self.camera.seated_ctrl.bounds_max_x = host_pos.x + 0.08;
                        self.camera.seated_ctrl.bounds_min_z = host_pos.z - 0.08;
                        self.camera.seated_ctrl.bounds_max_z = host_pos.z + 0.08;
                    }
                    self.camera.fly_ctrl.pos = host_pos;
                },
            }
        }
    }

    fn beginControlTransition(self: *App, ctrl_idx: usize) void {
        if (self.transition != null) return;
        const sc = self.activeScene() orelse return;
        if (ctrl_idx >= sc.controls.len) return;
        const ctrl = &sc.controls[ctrl_idx];
        if (ctrl.target_scene.len == 0) return;
        if (self.rest_pose != null) self.leaveCabinRestPose();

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
                if (self.press_item_idx != null and !self.pointer_locked) {
                    if (std.math.hypot(mx - self.press_x, my - self.press_y) > 8.0) {
                        self.press_item_idx = null;
                        self.drag_button = 1;
                        self.last_drag_x = mx;
                        self.last_drag_y = my;
                    }
                }
                if (self.press_place_click and !self.pointer_locked) {
                    if (std.math.hypot(mx - self.press_x, my - self.press_y) > 8.0) {
                        self.press_place_click = false;
                        self.drag_button = 1;
                        self.last_drag_x = mx;
                        self.last_drag_y = my;
                    }
                }
                if (self.rmb_down and !self.pointer_locked) {
                    if (std.math.hypot(mx - self.rmb_press_x, my - self.rmb_press_y) > 6.0) {
                        self.rmb_dragged = true;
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
                if (self.train_death_active) return;
                const mx: f32 = @floatCast(ev.x);
                const my: f32 = @floatCast(ev.y);
                if (!self.pointer_locked) {
                    self.ui.input.mouse_x = mx;
                    self.ui.input.mouse_y = my;
                    if (ev.key == 1) {
                        self.ui.input.mouse_down = true;
                        self.ui.input.mouse_pressed = true;
                    } else if (ev.key == 3) {
                        self.rmb_down = true;
                        self.rmb_dragged = false;
                        self.rmb_press_x = mx;
                        self.rmb_press_y = my;
                    }
                } else if (ev.key == 1) {
                    if (self.place_mode) {
                        self.confirmPlacement();
                        return;
                    }
                    const h_ctrl = self.currentHoveredControl();
                    if (self.currentHoveredWorldItem()) |hi| {
                        if (self.shouldPreferWorldItem(hi, h_ctrl)) {
                            self.pickupWorldItem(hi.item_idx);
                            return;
                        }
                    }
                    if (h_ctrl) |cidx| {
                        self.triggerControlIndex(cidx);
                        return;
                    }
                } else if (ev.key == 3) {
                    if (self.inventory.equippedIndex() != null) {
                        self.toggleEquippedItem();
                        return;
                    }
                }
                if (ev.key == 1 and !self.ui.wants_mouse and !self.pointer_locked and !self.show_help_modal and self.active_computer_idx == null and !self.overlay_open and !self.inventory_open and !self.isTabletFullView()) {
                    if (self.place_mode) {
                        self.press_place_click = true;
                        self.press_x = mx;
                        self.press_y = my;
                    } else {
                        const h_ctrl = self.currentHoveredControl();
                        if (self.currentHoveredWorldItem()) |hi| {
                            if (self.shouldPreferWorldItem(hi, h_ctrl)) {
                                self.press_item_idx = hi.item_idx;
                                self.press_x = mx;
                                self.press_y = my;
                            } else if (h_ctrl) |cidx| {
                                self.press_ctrl_idx = cidx;
                                self.press_x = mx;
                                self.press_y = my;
                            }
                        } else if (h_ctrl) |cidx| {
                            self.press_ctrl_idx = cidx;
                            self.press_x = mx;
                            self.press_y = my;
                        }
                    }
                }
                if (!self.ui.wants_mouse and !self.show_help_modal and self.active_computer_idx == null and !self.inventory_open and !self.isTabletFullView() and self.press_ctrl_idx == null and self.press_item_idx == null and !self.press_place_click) {
                    self.drag_button = ev.key;
                    self.last_drag_x = mx;
                    self.last_drag_y = my;
                }
            },
            .mouse_up => {
                if (ev.key == 1) {
                    self.ui.input.mouse_down = false;
                    self.ui.input.mouse_released = true;
                    if (self.press_place_click) {
                        self.press_place_click = false;
                        if (self.place_mode) {
                            self.confirmPlacement();
                        }
                    }
                    if (self.press_item_idx) |iidx| {
                        self.press_item_idx = null;
                        if (self.currentHoveredWorldItem()) |cur| {
                            if (cur.item_idx == iidx) {
                                self.pickupWorldItem(iidx);
                            }
                        }
                    }
                    if (self.press_ctrl_idx) |cidx| {
                        self.press_ctrl_idx = null;
                        if (self.currentHoveredControl()) |cur| {
                            if (cur == cidx) {
                                self.triggerControlIndex(cidx);
                            }
                        }
                    }
                } else if (ev.key == 3) {
                    const was_tap = self.rmb_down and !self.rmb_dragged;
                    self.rmb_down = false;
                    self.rmb_dragged = false;
                    if (was_tap and !self.ui.wants_mouse and !self.show_help_modal and !self.overlay_open and !self.inventory_open and self.active_computer_idx == null and !self.isTabletFullView()) {
                        if (self.inventory.equippedIndex() != null) {
                            self.toggleEquippedItem();
                        }
                    }
                }
                if (self.drag_button == ev.key) {
                    self.drag_button = 0;
                }
            },
            .scroll => {
                const dy: f32 = @floatCast(ev.y);
                const dx: f32 = @floatCast(ev.x);
                if (self.place_mode and !self.ui.wants_mouse and !self.isTabletFullView()) {
                    // On Linux/GTK4, Shift+wheel often reports delta on dx instead of dy; accept either axis.
                    const raw = if (@abs(dy) >= @abs(dx)) dy else dx;
                    const step: f32 = if (raw > 0.0) 15.0 else if (raw < 0.0) -15.0 else 0.0;
                    const shift_held = ((ev.mods & host.Mod.shift) != 0) or self.key_shift;
                    if (step != 0.0) {
                        if (shift_held) {
                            self.place_tilt_deg = @mod(self.place_tilt_deg + step + 360.0, 360.0);
                        } else {
                            self.place_yaw_deg = @mod(self.place_yaw_deg + step + 360.0, 360.0);
                        }
                    }
                } else if (!self.ui.wants_mouse and !self.isTabletFullView()) {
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
                if (self.crash_active) {
                    if (key == .space or key == .enter) self.respawnSkiffCheckpoint();
                    return;
                }
                if (self.train_death_active) {
                    return;
                }
                if (self.fuel_drone.active) {
                    if (self.fuel_drone.canSkip() and (key == .space or key == .enter or key == .escape)) {
                        self.finishFuelDroneDelivery(true);
                    }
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

                if (self.inventory_open) {
                    if (key == .escape or key == .i) {
                        self.setInventoryOpen(false);
                    }
                    return;
                }

                switch (key) {
                    .escape => {
                        if (self.place_mode) {
                            self.cancelPlacement(true);
                        } else if (self.pointer_locked) {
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
                    .i => {
                        self.cancelPlacement(false);
                        self.setInventoryOpen(!self.inventory_open);
                    },
                    .u => self.toggleEquippedItem(),
                    .b => {
                        if (self.inSkiff() and self.camera.craft_class == .dreadnaught) {
                            self.toggleBackupCam();
                        } else {
                            self.dropEquippedItem();
                        }
                    },
                    .f1, .slash => self.show_help_modal = !self.show_help_modal,
                    .f3 => self.show_perf_hud = !self.show_perf_hud,
                    .h => self.show_hud_bar = !self.show_hud_bar,
                    .g => {
                        self.guide_collapsed = !self.guide_collapsed;
                        self.persistUiVisibility();
                    },
                    .t => {
                        const now_on = self.tablet.toggleLoaded();
                        self.persistUiVisibility();
                        self.showToast(if (now_on) "Floating Tablet Loaded" else "Floating Tablet Dismissed");
                    },
                    .enter => {
                        if (self.place_mode) {
                            self.confirmPlacement();
                            return;
                        }
                        const h_ctrl = self.currentHoveredControl();
                        if (self.currentHoveredWorldItem()) |hi| {
                            if (self.shouldPreferWorldItem(hi, h_ctrl)) {
                                self.pickupWorldItem(hi.item_idx);
                                return;
                            }
                        }
                        if (h_ctrl) |cidx| {
                            self.triggerControlIndex(cidx);
                        }
                    },
                    .space => {
                        if (self.place_mode) {
                            self.confirmPlacement();
                            return;
                        }
                        const h_ctrl = self.currentHoveredControl();
                        if (self.currentHoveredWorldItem()) |hi| {
                            if (self.shouldPreferWorldItem(hi, h_ctrl)) {
                                self.pickupWorldItem(hi.item_idx);
                                return;
                            }
                        }
                        if (h_ctrl) |cidx| {
                            self.triggerControlIndex(cidx);
                        } else {
                            self.key_space = true;
                            self.jump_pressed = true;
                        }
                    },
                    .v => self.toggleViewPerspective(),
                    .tab => {
                        if (self.inSkiff()) {
                            self.toggleViewPerspective();
                        } else if (self.inSubwayCar()) {
                            self.showToast("Inside maglev train — exit only through the open doors at a station");
                        } else {
                            if (self.pointer_locked) _ = host.df_host_set_pointer_lock(self.host_handle, false);
                            self.camera.cycleMode();
                            self.showToastFmt("Camera: {s}", .{self.camera.modeName()});
                        }
                    },
                    .f => {
                        if (self.inSkiff()) {
                            self.showToast("In the skiff — press V to switch 1st/3rd person chase view");
                        } else if (self.inSubwayCar()) {
                            self.showToast("Inside maglev train — exit only through the open doors at a station");
                        } else {
                            const grounded = self.camera.primaryGroundedMode();
                            self.camera.setMode(if (self.camera.active_mode == .fly) grounded else .fly);
                            self.showToastFmt("Camera: {s}", .{self.camera.modeName()});
                        }
                    },
                    .o, .k6 => {
                        if (self.inSkiff()) {
                            self.toggleViewPerspective();
                        } else if (self.inSubwayCar()) {
                            self.showToast("Inside maglev train — exit only through the open doors at a station");
                        } else {
                            const grounded = self.camera.primaryGroundedMode();
                            self.camera.setMode(if (self.camera.active_mode == .orbit) grounded else .orbit);
                            self.showToastFmt("Camera: {s}", .{self.camera.modeName()});
                        }
                    },
                    .p => {
                        if (self.inSkiff() and self.camera.active_mode == .vehicle) {
                            self.toggleAutopilot();
                        } else if (self.place_mode) {
                            self.confirmPlacement();
                        } else {
                            self.beginPlacement();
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
                        } else if (self.inSubwayCar()) {
                            self.showToast("Inside maglev train — exit only through the open doors at a station");
                        } else {
                            self.camera.resetHome();
                            self.showToast("Returned to Home Anchor");
                        }
                    },
                    .k1 => self.triggerGlanceIndex(0),
                    .k2 => {
                        if (self.inSkiff() and self.camera.active_mode == .vehicle) {
                            self.key_strafe_up = true;
                        } else {
                            self.triggerGlanceIndex(1);
                        }
                    },
                    .k3 => self.triggerGlanceIndex(2),
                    .k4 => self.triggerGlanceIndex(3),
                    .k5 => self.triggerGlanceIndex(4),
                    .w => self.key_w = true,
                    .a => self.key_a = true,
                    .s => self.key_s = true,
                    .d => self.key_d = true,
                    .q => self.key_q = true,
                    .e => self.key_e = true,
                    .x => self.key_strafe_down = true,
                    .z => self.key_strafe_left = true,
                    .c => self.key_strafe_right = true,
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
                    .k2 => self.key_strafe_up = false,
                    .x => self.key_strafe_down = false,
                    .z => self.key_strafe_left = false,
                    .c => self.key_strafe_right = false,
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
        if (self.crash_active) {
            self.crash_timer = @max(0.0, self.crash_timer - dt);
            if (self.crash_timer <= 0.0) self.respawnSkiffCheckpoint();
        }
        if (self.train_death_active) {
            self.stepTrainDeath(dt);
        }

        if (self.transition == null and self.watcher.poll(now_sec)) {
            if (self.current_path) |cp| {
                const copy = self.gpa.dupe(u8, cp) catch null;
                if (copy) |c| {
                    defer self.gpa.free(c);
                    self.loadSceneFileEx(c, true);
                }
            }
        }
        if (self.transition == null and self.inv_watcher.poll(now_sec)) {
            if (self.inventory.reloadIfExternallyChanged(self.io)) {
                self.syncInventoryMesh();
                self.showToast("Inventory synced — custom fabricated item loaded");
            }
        }

        self.ui_time += dt;
        self.state.step(dt);
        // Drop tiles before the link step so the composite is rebuilt before this
        // frame evaluates it. Unloading a tile frees scene memory the stitch still aliases.
        if (self.transition == null and !self.paused and !self.crash_active) {
            if (self.activeScene()) |asc| {
                if (asc.tile_grid) |grid| {
                    const tile_anchor = if (self.fuel_drone.active) self.fuel_drone.anchorWorldPos() else self.camera.cur_pose.pos;
                    self.tiles.update(self.io, &self.links, &self.state, grid, self.current_path, tile_anchor);
                }
            }
        }
        if (self.transition == null and !self.crash_active) self.stepLinks(dt);
        if (!self.paused and !self.crash_active) {
            if (self.activeScene()) |active_sc| protocol_mod.stepSimulations(active_sc, &self.state, dt) catch {};
            self.scene_time += dt;
            // In-game hours: 1 real second ≈ 0.05 in-game hours (~3 min/orbit wall-clock for 10.7h).
            self.world_time_h += dt * (0.05);
            if (self.activeScene()) |asc| {
                remote_mod.publishOrbit(&self.state, self.world_time_h, asc.remotes, asc.environment.planet_dir);
            }
            self.processFuelCommerce();
            self.processQuincyJobs(dt);
            self.stepFuelDroneCutscene(dt);
            const inv_step = self.inventory.step(dt);
            if (inv_step.depleted_item_idx) |di| {
                audio.beep(200.0, 110, 2);
                if (di < self.inventory.items.items.len) {
                    const dit = &self.inventory.items.items[di];
                    if (dit.rechargeable) {
                        self.showToastFmt("{s} battery depleted (0%)", .{dit.name});
                    } else {
                        self.showToastFmt("{s} battery depleted — no recharge cell installed", .{dit.name});
                    }
                }
            }
            if (inv_step.should_autosave) {
                self.persistInventory();
            }
            self.stepPlacementAnim(dt);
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
            if (!self.crash_active) {
                self.stepAirlock(dt);
                self.syncSkiffSeating();
                self.syncCockpitControls();
            }

            if (!self.crash_active and !self.train_death_active and !self.fuel_drone.active and gp.connected and (gp.buttons_pressed & host.GamepadBtn.a) != 0) {
                if (self.currentHoveredControl()) |cidx| {
                    self.triggerControlIndex(cidx);
                }
            }

            if (self.fuel_drone.active) {
                const empty_cin = CameraInput{};
                if (!self.paused) self.stepSubwayAndSpaceport(&empty_cin, dt);
            } else if (self.train_death_active and !self.paused and self.transition == null) {
                // Let trains keep physically running past while the 5s death countdown plays out.
                const empty_cin = CameraInput{};
                self.stepSubwayAndSpaceport(&empty_cin, dt);
            } else if (!self.crash_active and !self.train_death_active and self.transition == null and self.active_computer_idx == null and !self.inventory_open and !self.isTabletFullView()) {
                var move_fwd: f32 = (if (self.key_w) @as(f32, 1) else 0) - (if (self.key_s) @as(f32, 1) else 0);
                var move_right: f32 = (if (self.key_d) @as(f32, 1) else 0) - (if (self.key_a) @as(f32, 1) else 0);
                var move_up: f32 = (if (self.key_e) @as(f32, 1) else 0) - (if (self.key_q) @as(f32, 1) else 0);
                const strafe_right: f32 = (if (self.key_strafe_right) @as(f32, 1) else 0) - (if (self.key_strafe_left) @as(f32, 1) else 0);
                const strafe_up: f32 = (if (self.key_strafe_up) @as(f32, 1) else 0) - (if (self.key_strafe_down) @as(f32, 1) else 0);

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
                const veh_spd: f32 = if (self.camera.craft_class == .dreadnaught) 42.0 else 28.0;
                var cin = CameraInput{
                    .move_fwd = m.clamp(move_fwd, -1, 1),
                    .move_right = m.clamp(move_right, -1, 1),
                    .move_up = m.clamp(move_up, -1, 1),
                    .strafe_right = m.clamp(strafe_right, -1, 1),
                    .strafe_up = m.clamp(strafe_up, -1, 1),
                    .chase_view = self.inSkiff() and self.settings.view == .third_person,
                    .boost = self.key_shift or (flying and self.key_space),
                    .jump = walking and self.jump_pressed,
                    .look_dx = look_dx,
                    .look_dy = look_dy,
                    .pan_dx = self.pending_pan_dx,
                    .pan_dy = self.pending_pan_dy,
                    .zoom_delta = self.pending_zoom,
                    .viewport_h = self.logical_h,
                    .fly_speed = if (self.camera.active_mode == .vehicle) veh_spd else 2.6,
                };
                self.jump_pressed = false;
                self.settings.applyToInput(&cin);
                if (self.rest_pose != null) {
                    cin.move_fwd = 0.0;
                    cin.move_right = 0.0;
                    cin.move_up = 0.0;
                    cin.jump = false;
                    cin.pan_dx = 0.0;
                    cin.pan_dy = 0.0;
                }
                const strafe_burn = if (self.camera.active_mode == .vehicle)
                    m.clamp(@abs(cin.strafe_right) + @abs(cin.strafe_up), 0.0, 2.0)
                else
                    0.0;
                self.state.setRuntime("skiff_strafe_burn", strafe_burn, true) catch {};
                if (self.camera.active_mode == .vehicle) {
                    if (self.camera.craft_class == .dreadnaught) {
                        // Capital Dreadnaught runs on onboard heavy fusion reactor (no skiff deuterium tether).
                        cin.has_fuel = true;
                    } else {
                        const tethered = !self.isScene("tau9_space.dfs") and self.inCargoAirlock() and vehicle_mod.fuelLineConnected(&self.state);
                        const cur_fuel = self.state.getOrDefault(vehicle_mod.FUEL_VAR, vehicle_mod.START_FUEL);
                        if (cur_fuel <= 0.001 or tethered) {
                            cin.has_fuel = false;
                            cin.fly_speed = 0;
                            cin.boost = false;
                        } else {
                            cin.has_fuel = true;
                            // Both main/retro thrusters AND RCS attitude jets consume propellant!
                            const lin_burn = @abs(self.camera.throttle) * (if (cin.boost) @as(f32, 1.15) else 0.70);
                            const rcs_burn = self.camera.rcsTotalLevel() * 0.22;
                            const strafe_fuel_burn = strafe_burn * 0.34;
                            _ = vehicle_mod.burnFuel(&self.state, lin_burn + rcs_burn + strafe_fuel_burn, dt);
                        }
                    }
                }
                self.stepSubwayAndSpaceport(&cin, dt);
                if (!self.crash_active and !self.train_death_active) {
                    if (self.spaceport.capture_active) {
                        // The arm sequencer owns motion and throttles throughout capture.
                        self.camera.resetThrusters();
                        self.camera.throttle = 0.0;
                        self.camera.airspeed = self.spaceport.capture_start_airspeed *
                            (1.0 - m.smoothstep(0.0, 0.64, self.spaceport.captureProgress()));
                    } else {
                        const previous_vehicle_pos: ?m.Vec3 = if (self.camera.active_mode == .vehicle and self.camera.craft_class == .skiff)
                            self.camera.fly_ctrl.pos
                        else
                            null;
                        self.camera.update(&cin, dt);
                        if (self.camera.active_mode == .walk and !self.camera.cockpit_locked) {
                            const cur_x = self.camera.seated_ctrl.seat_anchor.x + self.camera.seated_ctrl.scoot_offset.x;
                            const cur_z = self.camera.seated_ctrl.seat_anchor.z + self.camera.seated_ctrl.scoot_offset.z;
                            const pushed = self.inventory.resolvePlayerSolidCollision(
                                cur_x,
                                cur_z,
                                self.camera.seated_ctrl.floor_y,
                                cam_mod.WALKER_BODY_RADIUS,
                            );
                            if (@abs(pushed[0] - cur_x) > 1e-4 or @abs(pushed[1] - cur_z) > 1e-4) {
                                self.camera.seated_ctrl.scoot_offset.x += pushed[0] - cur_x;
                                self.camera.seated_ctrl.scoot_offset.z += pushed[1] - cur_z;
                                self.camera.cur_pose = self.camera.seated_ctrl.currentPose();
                            }
                        }
                        if ((self.isScene("quincy_hub.dfs") or self.isScene("quincy_subway.dfs")) and
                            !self.camera.cockpit_locked and
                            (self.camera.active_mode == .walk or self.camera.active_mode == .seated))
                        {
                            const sc_post = &self.camera.seated_ctrl;
                            const post_foot = m.Vec3.init(
                                sc_post.seat_anchor.x + sc_post.scoot_offset.x,
                                sc_post.seat_anchor.y,
                                sc_post.seat_anchor.z + sc_post.scoot_offset.z,
                            );
                            const post_hit = self.subway.checkMovingTrainHit(post_foot, sc_post.floor_y, dt);
                            if (post_hit.line != .none) {
                                self.beginTrainDeath(post_hit.line, post_hit.speed);
                            } else {
                                self.subway.enforceContainment(sc_post);
                                self.camera.cur_pose = sc_post.currentPose();
                            }
                        }
                        if (self.camera.seated_ctrl.fall_stun_started) {
                            self.showToastFmt(
                                "HARD LANDING • {d:.0}m fall • stunned briefly, then you can stand and continue",
                                .{self.camera.seated_ctrl.last_fall_height},
                            );
                        }
                        self.stepAutopilot(dt);
                        self.stepContinuousFlight(if (gp.connected) gp.rt else 0.0, dt, previous_vehicle_pos);
                        if (!self.crash_active) self.syncCockpitControls();
                    }
                }
            }

            self.pending_look_dx = 0;
            self.pending_look_dy = 0;
            self.pending_pan_dx = 0;
            self.pending_pan_dy = 0;
            self.pending_zoom = 0;
        }

        self.updateSkiffThrusterAudio();
        self.updateBackupSonarAudio(dt);

        const gms: f32 = @floatCast(self.renderer.lastGpuMs());
        self.perf.push(raw_frame_ms, gms);

        self.publishSkiffInstruments();
        // World copy of the cabin collapses while the flying shell or drone cutscene skiff is drawn.
        const follower = self.flightCabinActive();
        const drone_cutscene = self.fuel_drone.active;
        self.state.setRuntime("skiff_cabin_hide", if (follower or drone_cutscene) 0.0 else 1.0, true) catch {};
        const avatar_can_walk = self.camera.active_mode == .walk and
            !self.camera.cockpit_locked and self.rest_pose == null;
        const avatar_input_motion = self.key_w or self.key_a or self.key_s or self.key_d;
        const avatar_motion_target: f32 = if (avatar_can_walk and avatar_input_motion) 1.0 else 0.0;
        self.avatar_walk_amount += (avatar_motion_target - self.avatar_walk_amount) * (1.0 - @exp(-10.0 * dt));
        if (self.avatar_walk_amount > 0.001) {
            self.avatar_walk_phase += dt * (7.5 + 2.0 * self.avatar_walk_amount);
        }
        const cam_basis = self.renderCameraBasis();
        const atlas_ptr: ?*const FontAtlas = if (self.font_atlas) |*fa| fa else null;
        if (self.activeScene()) |asc| {
            if (self.activeCompiled()) |acomp| {
                self.frame_state.evaluateWithState(asc, acomp, atlas_ptr, cam_basis, self.scene_time, &self.state) catch {};
            }
        }
        self.syncInventoryMesh();
        const embarked_for_items = self.forceFirstPerson();
        const third_person_items = self.settings.view == .third_person and !embarked_for_items;
        const avatar_world_for_items: ?m.Mat4 = if (self.avatar_ready and third_person_items)
            self.playerBodyWorld()
        else
            null;
        self.inventory.evaluateFrameEx(
            self.current_path,
            &self.links,
            cam_basis,
            avatar_world_for_items,
            self.avatar_walk_phase,
            self.avatar_walk_amount,
            third_person_items,
            embarked_for_items,
            self.scene_time,
            atlas_ptr,
            &self.frame_state,
            if (self.place_anim.active) &self.place_anim else null,
        );
        self.updatePlacementTarget();
        self.render_cfg.item_nodes = self.inventory.node_gpus.items;
        self.render_cfg.item_mats = self.inventory.mat_gpus.items;

        self.buildUi();
        self.tablet.step(dt);
        if (self.tablet.syncBank(&self.state, &self.bank_session)) {
            self.persistSave();
        }
        const map_snap = self.buildMapSnapshot();
        self.recordCurrentRoomVisit(&map_snap);
        self.tablet.syncMap(&map_snap);
        if (self.tablet.map_ui.takeQtpRouteRequest()) |route| {
            self.state.setEx("qtp_route", @floatFromInt(route), true) catch {};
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
        const drone_ap = if (drone_cutscene) self.fuel_drone.animParams() else fuel_drone_mod.AnimParams{};
        const avatar_available = self.avatar_ready and !embarked and !(drone_cutscene and drone_ap.cockpit_shot);
        self.render_cfg.avatar = if (avatar_available and (self.settings.view == .third_person or drone_cutscene))
            self.playerAvatarDraw(.full)
        else
            null;
        self.render_cfg.first_person_body = if (avatar_available and !drone_cutscene and self.settings.view == .first_person)
            self.playerAvatarDraw(.first_person)
        else
            null;
        self.render_cfg.mirror_avatar = if (avatar_available)
            self.playerAvatarDraw(.full)
        else
            null;
        const pit_anchor = if (self.camera.cockpit_locked)
            self.camera.seated_ctrl.seat_anchor
        else
            self.camera.fly_ctrl.pos;
        self.render_cfg.pit_nodes = &.{};
        self.render_cfg.pit_mats = &.{};
        self.render_cfg.pit_use_dread = false;
        self.render_cfg.drone_nodes = &.{};
        self.render_cfg.drone_mats = &.{};
        if (drone_cutscene and self.pit_ready) {
            if (self.pit_scene) |*psc| {
                if (self.pit_compiled) |*pcomp| {
                    self.state.setRuntime("skiff_cabin_hide", 1.0, true) catch {};
                    self.state.setRuntime(
                        "skiff_third_person",
                        if (!drone_ap.cockpit_shot and self.fuel_drone.was_boarded) 1.0 else 0.0,
                        true,
                    ) catch {};
                    self.pit_frame.evaluateWithState(psc, pcomp, atlas_ptr, cam_basis, self.scene_time, &self.state) catch {};
                    const mount = self.fuel_drone.skiff_mount;
                    for (self.pit_frame.node_gpus.items) |*node| {
                        const local = m.Mat4{ .cols = .{ node.col0, node.col1, node.col2, node.col3 } };
                        node.* = eval.NodeGpu.fromMat4(mount.mul(local));
                    }
                    for (self.pit_frame.world_quads.items) |quad| {
                        if (self.frame_state.world_quads.items.len >= 24000) break;
                        self.frame_state.world_quads.append(self.gpa, transformQuad(quad, mount)) catch break;
                    }
                    self.render_cfg.pit_nodes = self.pit_frame.node_gpus.items;
                    self.render_cfg.pit_mats = self.pit_frame.mat_gpus.items;
                    self.render_cfg.pit_use_dread = false;
                }
            }
        } else if (follower) {
            const use_dread = self.camera.craft_class == .dreadnaught;
                const psc_ptr: ?*const model.Scene = if (use_dread)
                (if (self.dread_scene) |*d| d else null)
            else
                (if (self.pit_scene) |*p| p else null);
            const pcomp_ptr: ?*const eval.CompiledWorkspace = if (use_dread)
                (if (self.dread_compiled) |*dc| dc else null)
            else
                (if (self.pit_compiled) |*pc| pc else null);
            if (psc_ptr) |psc| {
                if (pcomp_ptr) |pcomp| {
                    self.state.setRuntime("skiff_cabin_hide", 1.0, true) catch {};
                    self.pit_frame.evaluateWithState(psc, pcomp, atlas_ptr, cam_basis, self.scene_time, &self.state) catch {};
                    const eye = if (self.camera.active_mode == .vehicle)
                        self.camera.fly_ctrl.pos
                    else if (self.camera.cockpit_locked)
                        self.camera.seated_ctrl.seat_anchor
                    else
                        self.camera.cur_pose.pos;
                    const seat_local = if (use_dread) spaceport_mod.DREAD_SEAT_EYE_LOCAL else spaceport_mod.SKIFF_SEAT_EYE_LOCAL;
                    const mount = avatar_mod.craftMount(
                        eye,
                        seat_local,
                        self.camera.hull_right,
                        self.camera.hull_up,
                        self.camera.hull_fwd,
                    );
                    for (self.pit_frame.node_gpus.items) |*node| {
                        const local = m.Mat4{ .cols = .{ node.col0, node.col1, node.col2, node.col3 } };
                        node.* = eval.NodeGpu.fromMat4(mount.mul(local));
                    }
                    for (self.pit_frame.world_quads.items) |quad| {
                        if (self.frame_state.world_quads.items.len >= 24000) break;
                        self.frame_state.world_quads.append(self.gpa, transformQuad(quad, mount)) catch break;
                    }
                    self.render_cfg.pit_nodes = self.pit_frame.node_gpus.items;
                    self.render_cfg.pit_mats = self.pit_frame.mat_gpus.items;
                    self.render_cfg.pit_use_dread = use_dread;
                }
            }

        } else if (!self.inSkiff() and self.isScene("quincy_hub.dfs") and self.pit_ready and self.camera.craft_class == .skiff and self.landed_skiff_pos != null) {
            // Parked/disembarked Quincy skiff at custom landing position: canonical flown/chase model.
            if (self.pit_scene) |*psc| {
                if (self.pit_compiled) |*pcomp| {
                    self.state.setRuntime("skiff_cabin_hide", 0.0, true) catch {};
                    self.state.setRuntime("skiff_third_person", 0.0, true) catch {};
                    self.pit_frame.evaluateWithState(psc, pcomp, atlas_ptr, cam_basis, self.scene_time, &self.state) catch {};
                    const pos = self.landed_skiff_pos.?;
                    const yaw = std.math.degreesToRadians(self.landed_skiff_yaw_deg);
                    const fwd = m.Vec3.init(-@sin(yaw), 0.0, -@cos(yaw));
                    const right = m.Vec3.init(@cos(yaw), 0.0, -@sin(yaw));
                    const up = m.Vec3.up;
                    const seat_local = spaceport_mod.SKIFF_SEAT_EYE_LOCAL;
                    const eye = m.Vec3.init(pos.x, pos.y + self.landed_skiff_floor_y + seat_local.y, pos.z - 0.35);
                    const origin = eye
                        .sub(right.scale(seat_local.x))
                        .sub(up.scale(seat_local.y))
                        .sub(fwd.scale(seat_local.z));
                    const parked_mount = m.Mat4{ .cols = .{
                        m.Vec4.init(right.x, right.y, right.z, 0),
                        m.Vec4.init(up.x, up.y, up.z, 0),
                        m.Vec4.init(fwd.x, fwd.y, fwd.z, 0),
                        m.Vec4.init(origin.x, origin.y, origin.z, 1),
                    } };
                    for (self.pit_frame.node_gpus.items) |*node| {
                        const local = m.Mat4{ .cols = .{ node.col0, node.col1, node.col2, node.col3 } };
                        node.* = eval.NodeGpu.fromMat4(parked_mount.mul(local));
                    }
                    for (self.pit_frame.world_quads.items) |quad| {
                        if (self.frame_state.world_quads.items.len >= 24000) break;
                        self.frame_state.world_quads.append(self.gpa, transformQuad(quad, parked_mount)) catch break;
                    }
                    self.render_cfg.pit_nodes = self.pit_frame.node_gpus.items;
                    self.render_cfg.pit_mats = self.pit_frame.mat_gpus.items;
                    self.render_cfg.pit_use_dread = false;
                }
            }
        } else if (!self.inSkiff() and self.isScene("quincy_hub.dfs") and self.pit_ready and self.camera.craft_class == .skiff) {
            // Default Quincy parked position (no custom landing recorded): canonical flown/chase model.
            if (self.pit_scene) |*psc| {
                if (self.pit_compiled) |*pcomp| {
                    const park_x = self.state.getOrDefault("qtp_skiff_park_x", 0.0);
                    const park_y = self.state.getOrDefault("qtp_skiff_park_y", 0.0);
                    const park_z = self.state.getOrDefault("qtp_skiff_park_z", 14.0);
                    const park_yaw = self.state.getOrDefault("qtp_skiff_park_yaw", 0.0);
                    self.state.setRuntime("skiff_cabin_hide", 0.0, true) catch {};
                    self.state.setRuntime("skiff_third_person", 0.0, true) catch {};
                    self.pit_frame.evaluateWithState(psc, pcomp, atlas_ptr, cam_basis, self.scene_time, &self.state) catch {};
                    const yaw = std.math.degreesToRadians(park_yaw);
                    const fwd = m.Vec3.init(-@sin(yaw), 0.0, -@cos(yaw));
                    const right = m.Vec3.init(@cos(yaw), 0.0, -@sin(yaw));
                    const up = m.Vec3.up;
                    const seat_local = spaceport_mod.SKIFF_SEAT_EYE_LOCAL;
                    // park vars store seat-eye-ish anchor (x,y,z) where z was saved as seat_eye.z+0.35; approximate hull origin.
                    const eye = m.Vec3.init(park_x, park_y + seat_local.y, park_z - 0.35);
                    const origin = eye.sub(right.scale(seat_local.x)).sub(up.scale(seat_local.y)).sub(fwd.scale(seat_local.z));
                    const parked_mount = m.Mat4{ .cols = .{
                        m.Vec4.init(right.x, right.y, right.z, 0),
                        m.Vec4.init(up.x, up.y, up.z, 0),
                        m.Vec4.init(fwd.x, fwd.y, fwd.z, 0),
                        m.Vec4.init(origin.x, origin.y, origin.z, 1),
                    } };
                    for (self.pit_frame.node_gpus.items) |*node| {
                        const local = m.Mat4{ .cols = .{ node.col0, node.col1, node.col2, node.col3 } };
                        node.* = eval.NodeGpu.fromMat4(parked_mount.mul(local));
                    }
                    for (self.pit_frame.world_quads.items) |quad| {
                        if (self.frame_state.world_quads.items.len >= 24000) break;
                        self.frame_state.world_quads.append(self.gpa, transformQuad(quad, parked_mount)) catch break;
                    }
                    // Only show when not actively flying/boarding this skiff in this scene.
                    if (!(self.inSkiff() and self.flightCabinActive())) {
                        self.render_cfg.pit_nodes = self.pit_frame.node_gpus.items;
                        self.render_cfg.pit_mats = self.pit_frame.mat_gpus.items;
                        self.render_cfg.pit_use_dread = false;
                    }
                }
            }
        }
        if (drone_cutscene and self.drone_ready) {
            if (self.drone_scene) |*dsc| {
                if (self.drone_compiled) |*dcomp| {
                    self.drone_frame.evaluateWithState(dsc, dcomp, atlas_ptr, cam_basis, self.scene_time, &self.state) catch {};
                    const dmount = self.fuel_drone.droneWorldMount();
                    for (self.drone_frame.node_gpus.items) |*node| {
                        const local = m.Mat4{ .cols = .{ node.col0, node.col1, node.col2, node.col3 } };
                        node.* = eval.NodeGpu.fromMat4(dmount.mul(local));
                    }
                    for (self.drone_frame.world_quads.items) |quad| {
                        if (self.frame_state.world_quads.items.len >= 24000) break;
                        self.frame_state.world_quads.append(self.gpa, transformQuad(quad, dmount)) catch break;
                    }
                    self.render_cfg.drone_nodes = self.drone_frame.node_gpus.items;
                    self.render_cfg.drone_mats = self.drone_frame.mat_gpus.items;
                }
            }
        }
        if (self.crash_active and self.camera.craft_class == .skiff) {
            // The chase camera now sees the expanding blast, not an intact ship frozen inside it.
            self.render_cfg.pit_nodes = &.{};
            self.render_cfg.pit_mats = &.{};
            self.render_cfg.pit_use_dread = false;
        }
        // The stitched cabin (or the flying copy) is the cockpit. The box frame is only a fallback.
        self.render_cfg.cockpit = if (self.cockpit_ready and embarked and !self.pit_ready)
            .{
                .world = avatar_mod.cockpitMatrix(pit_anchor, self.camera.hull_right, self.camera.hull_up, self.camera.hull_fwd),
                .mats = avatar_mod.cockpitMaterials(),
            }
        else
            null;

        self.render_cfg.backup_cam = if (self.shouldShowBackupCam()) blk: {
            const br = self.backupCamRect();
            break :blk .{
                .cam = self.dreadnaughtBackupCamBasis(),
                .rect_x = br.x,
                .rect_y = br.y,
                .rect_w = br.w,
                .rect_h = br.h,
            };
        } else null;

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

    fn toggleBackupCam(self: *App) void {
        const currently_on = self.shouldShowBackupCam();
        self.backup_cam_override = if (currently_on) .force_off else .force_on;
        self.showToast(if (currently_on) "Rear Backup Camera hidden (press B to reopen)" else "Wide-Angle Rear Backup Camera active (108 deg + Smart Bay Guides)");
    }

    fn shouldShowBackupCam(self: *const App) bool {
        if (self.transition != null or self.overlay_open or self.show_help_modal or self.isTabletFullView()) return false;
        if (!self.inSkiff() or self.camera.craft_class != .dreadnaught) return false;
        if (self.camera.active_mode != .vehicle or self.camera.cockpit_locked) return false;
        if (self.spaceport.held_dock != null or self.spaceport.capture_active) return false;
        switch (self.backup_cam_override) {
            .force_on => return true,
            .force_off => return false,
            .auto => {},
        }
        const reversing = self.camera.throttle < -0.005 or self.camera.airspeed < -0.25 or self.key_q;
        if (reversing) return true;
        if (self.assignedBayWorldPos()) |bay| {
            const dist = self.skiffAnchorEye().sub(bay.hold_eye).len();
            if (dist <= 420.0) return true;
        }
        return false;
    }

    fn backupCamRect(self: *const App) Rect {
        const w = m.clamp(self.logical_w * 0.36, self.ui.theme.px(340), self.ui.theme.px(520));
        const h = w * 0.58;
        const x = (self.logical_w - w) * 0.5;
        const y = if (x < self.ui.theme.px(278)) self.ui.theme.px(52) else self.ui.theme.px(14);
        return .{ .x = x, .y = y, .w = w, .h = h };
    }

    fn dreadnaughtHullMount(self: *const App) m.Mat4 {
        const eye = if (self.camera.active_mode == .vehicle)
            self.camera.fly_ctrl.pos
        else if (self.camera.cockpit_locked)
            self.camera.seated_ctrl.seat_anchor
        else
            self.camera.cur_pose.pos;
        return avatar_mod.craftMount(
            eye,
            spaceport_mod.DREAD_SEAT_EYE_LOCAL,
            self.camera.hull_right,
            self.camera.hull_up,
            self.camera.hull_fwd,
        );
    }

    fn dreadnaughtBackupCamBasis(self: *const App) cam_mod.CameraBasis {
        const mount = self.dreadnaughtHullMount();
        const cam_p4 = mount.mulVec4(m.Vec4.init(0.0, 18.2, 6.8, 1.0));
        const pitch_rad = std.math.degreesToRadians(-8.0);
        const b_fwd = self.camera.hull_fwd.scale(-@cos(pitch_rad)).add(self.camera.hull_up.scale(@sin(pitch_rad))).normalize();
        const b_right = b_fwd.cross(self.camera.hull_up).normalize();
        const b_up = b_right.cross(b_fwd).normalize();
        const fov_deg: f32 = 108.0;
        return .{
            .pos = m.Vec3.init(cam_p4.x, cam_p4.y, cam_p4.z),
            .right = b_right,
            .up = b_up,
            .fwd = b_fwd,
            .fov_deg = fov_deg,
            .fov_tan = @tan(std.math.degreesToRadians(fov_deg) * 0.5),
            .near = 0.35,
            .far = 6000.0,
        };
    }

    fn projectWorldToRect(vp: m.Mat4, world: m.Vec3, rect: Rect) ?m.Vec2 {
        const clip = vp.mulVec4(m.Vec4.fromVec3(world, 1.0));
        if (clip.w <= 0.15) return null;
        const nx = clip.x / clip.w;
        const ny = clip.y / clip.w;
        return m.Vec2.init(
            rect.x + (nx * 0.5 + 0.5) * rect.w,
            rect.y + (0.5 - ny * 0.5) * rect.h,
        );
    }

    fn drawProjectedLine(dl: *DrawList, vp: m.Mat4, rect: Rect, a: m.Vec3, b: m.Vec3, thickness: f32, color: m.Vec4) void {
        var ca = vp.mulVec4(m.Vec4.fromVec3(a, 1.0));
        var cb = vp.mulVec4(m.Vec4.fromVec3(b, 1.0));
        const min_w: f32 = 0.25;
        if (ca.w <= min_w and cb.w <= min_w) return;
        if (ca.w <= min_w) {
            const t = (min_w - ca.w) / (cb.w - ca.w);
            ca = m.Vec4.init(
                m.lerp(ca.x, cb.x, t),
                m.lerp(ca.y, cb.y, t),
                m.lerp(ca.z, cb.z, t),
                min_w,
            );
        } else if (cb.w <= min_w) {
            const t = (min_w - cb.w) / (ca.w - cb.w);
            cb = m.Vec4.init(
                m.lerp(cb.x, ca.x, t),
                m.lerp(cb.y, ca.y, t),
                m.lerp(cb.z, ca.z, t),
                min_w,
            );
        }
        const ax = rect.x + ((ca.x / ca.w) * 0.5 + 0.5) * rect.w;
        const ay = rect.y + (0.5 - (ca.y / ca.w) * 0.5) * rect.h;
        const bx = rect.x + ((cb.x / cb.w) * 0.5 + 0.5) * rect.w;
        const by = rect.y + (0.5 - (cb.y / cb.w) * 0.5) * rect.h;
        dl.line(ax, ay, bx, by, thickness, color);
    }

    fn drawCockpitAssignedBayMarker(self: *App, atlas: *const FontAtlas) void {
        if (self.transition != null or self.overlay_open or self.show_help_modal or self.isTabletFullView()) return;
        if (!self.inSkiff() or self.camera.craft_class != .dreadnaught or self.camera.active_mode != .vehicle) return;
        const bay = self.assignedBayWorldPos() orelse return;

        const full_rect = Rect{ .x = 0, .y = 0, .w = self.logical_w, .h = self.logical_h };
        const aspect = self.logical_w / @max(self.logical_h, 1.0);
        const cam = self.camera.basis();
        const vp = cam.viewProj(aspect);
        const target = bay.keel_center;
        const dist = self.skiffAnchorEye().sub(bay.hold_eye).len();
        const pulse = 0.5 + 0.5 * @sin(self.ui_time * 5.0);
        const in_range = dist <= spaceport_mod.DREAD_CATCH_RADIUS;
        const col = if (in_range)
            m.Vec4.init(0.24, 0.98, 0.58, 0.95)
        else
            m.Vec4.init(0.28, 0.95, 0.80, 0.88);
        const clip = vp.mulVec4(m.Vec4.fromVec3(target, 1.0));
        const in_front = clip.w > 0.2;
        const nx = if (in_front) clip.x / clip.w else -clip.x / @max(@abs(clip.w), 0.2);
        const ny = if (in_front) clip.y / clip.w else -clip.y / @max(@abs(clip.w), 0.2);
        const on_screen = in_front and @abs(nx) <= 0.92 and @abs(ny) <= 0.88;

        var lbl_buf: [64]u8 = undefined;
        const lbl = std.fmt.bufPrint(
            &lbl_buf,
            "BAY {d:0>2} ({s}-{s})  {d:.0}m",
            .{ bay.dock.bayNumber(), bay.dock.deckLabel(), bay.dock.laneLabel(), dist },
        ) catch "ASSIGNED BAY";

        if (on_screen) {
            const sx = full_rect.x + (nx * 0.5 + 0.5) * full_rect.w;
            const sy = full_rect.y + (0.5 - ny * 0.5) * full_rect.h;
            const r = self.ui.theme.px(18.0 + 3.0 * pulse);
            const arm = self.ui.theme.px(7.0);
            // Corner target brackets around the assigned bay
            self.ui.dl.line(sx - r, sy - r, sx - r + arm, sy - r, 2.2, col);
            self.ui.dl.line(sx - r, sy - r, sx - r, sy - r + arm, 2.2, col);
            self.ui.dl.line(sx + r, sy - r, sx + r - arm, sy - r, 2.2, col);
            self.ui.dl.line(sx + r, sy - r, sx + r, sy - r + arm, 2.2, col);
            self.ui.dl.line(sx - r, sy + r, sx - r + arm, sy + r, 2.2, col);
            self.ui.dl.line(sx - r, sy + r, sx - r, sy + r - arm, 2.2, col);
            self.ui.dl.line(sx + r, sy + r, sx + r - arm, sy + r, 2.2, col);
            self.ui.dl.line(sx + r, sy + r, sx + r, sy + r - arm, 2.2, col);
            // Inner diamond
            const d = self.ui.theme.px(6.5);
            self.ui.dl.line(sx, sy - d, sx + d, sy, 1.6, col);
            self.ui.dl.line(sx + d, sy, sx, sy + d, 1.6, col);
            self.ui.dl.line(sx, sy + d, sx - d, sy, 1.6, col);
            self.ui.dl.line(sx - d, sy, sx, sy - d, 1.6, col);

            const tw = atlas.measureWidth(lbl, self.ui.theme.px(11.0));
            const pill = Rect{
                .x = sx - tw * 0.5 - self.ui.theme.px(8),
                .y = sy + r + self.ui.theme.px(6),
                .w = tw + self.ui.theme.px(16),
                .h = self.ui.theme.px(20),
            };
            self.ui.dl.roundedRect(pill, m.Vec4.init(0.03, 0.08, 0.09, 0.78), self.ui.theme.px(5), col, 1.2, 0);
            self.ui.dl.textInRect(atlas, pill, self.ui.theme.px(11.0), lbl, col, .center);
        } else if (!self.shouldShowBackupCam()) {
            // Subtle off-screen directional indicator when backup cam isn't open
            const pad_x = self.ui.theme.px(74);
            const pad_y = self.ui.theme.px(76);
            const ex = m.clamp((nx * 0.5 + 0.5) * self.logical_w, pad_x, self.logical_w - pad_x);
            const ey = m.clamp((0.5 - ny * 0.5) * self.logical_h, pad_y, self.logical_h - pad_y);
            const tw = atlas.measureWidth(lbl, self.ui.theme.px(10.5));
            const pill = Rect{
                .x = ex - tw * 0.5 - self.ui.theme.px(8),
                .y = ey - self.ui.theme.px(10),
                .w = tw + self.ui.theme.px(16),
                .h = self.ui.theme.px(20),
            };
            self.ui.dl.roundedRect(pill, m.Vec4.init(0.03, 0.08, 0.09, 0.75), self.ui.theme.px(5), col, 1.2, 0);
            self.ui.dl.textInRect(atlas, pill, self.ui.theme.px(10.5), lbl, col, .center);
        }
    }

    fn drawBackupCameraOverlay(self: *App, atlas: *const FontAtlas) void {
        if (!self.shouldShowBackupCam()) return;
        const rect = self.backupCamRect();
        const bcam = self.dreadnaughtBackupCamBasis();
        const b_aspect = rect.w / @max(rect.h, 1.0);
        const vp = bcam.viewProj(b_aspect);
        const mount = self.dreadnaughtHullMount();

        const bay_opt = self.assignedBayWorldPos();
        const ship_eye = self.skiffAnchorEye();
        const aligned = self.camera.hull_fwd.x >= spaceport_mod.DREAD_BACKUP_MIN_FWD_X;
        const dist = if (bay_opt) |bay| ship_eye.sub(bay.hold_eye).len() else 999.0;
        const dist_to_catch = @max(0.0, dist - spaceport_mod.DREAD_CATCH_RADIUS);
        const in_range = bay_opt != null and dist <= spaceport_mod.DREAD_CATCH_RADIUS;
        const pulse = 0.5 + 0.5 * @sin(self.ui_time * 6.0);

        const col_green = m.Vec4.init(0.22, 0.96, 0.56, 0.92);
        const col_amber = m.Vec4.init(0.98, 0.74, 0.22, 0.92);
        const col_cyan = m.Vec4.init(0.32, 0.88, 1.0, 0.88);
        const col_red = m.Vec4.init(1.0, 0.28, 0.24, 0.96);

        const frame_col = if (self.spaceport.wrong_bay_alert_sec > 0.0 or self.spaceport.nose_in_alert_sec > 0.0)
            col_red
        else if (in_range and aligned)
            col_green
        else if (!aligned and bay_opt != null)
            col_amber
        else
            col_cyan;

        self.ui.dl.pushClip(rect);

        // 1. 3D-Projected Hull Clearance Corridor Rails (exact 38m Dreadnaught beam width: x = +-19m)
        const rail_y: f32 = 4.5;
        const rail_x: f32 = 19.0;
        const zones = [_]struct { z0: f32, z1: f32, col: m.Vec4, thick: f32 }{
            .{ .z0 = 18.0, .z1 = 48.0, .col = m.Vec4.init(0.22, 0.96, 0.56, 0.88), .thick = 2.4 },
            .{ .z0 = 48.0, .z1 = 88.0, .col = m.Vec4.init(0.98, 0.76, 0.24, 0.78), .thick = 2.0 },
            .{ .z0 = 88.0, .z1 = 138.0, .col = m.Vec4.init(0.32, 0.86, 1.0, 0.62), .thick = 1.7 },
        };
        for (zones) |z| {
            const p_l0 = mount.mulVec4(m.Vec4.init(-rail_x, rail_y, z.z0, 1.0));
            const p_l1 = mount.mulVec4(m.Vec4.init(-rail_x, rail_y, z.z1, 1.0));
            const p_r0 = mount.mulVec4(m.Vec4.init(rail_x, rail_y, z.z0, 1.0));
            const p_r1 = mount.mulVec4(m.Vec4.init(rail_x, rail_y, z.z1, 1.0));
            const l0 = m.Vec3.init(p_l0.x, p_l0.y, p_l0.z);
            const l1 = m.Vec3.init(p_l1.x, p_l1.y, p_l1.z);
            const r0 = m.Vec3.init(p_r0.x, p_r0.y, p_r0.z);
            const r1 = m.Vec3.init(p_r1.x, p_r1.y, p_r1.z);
            drawProjectedLine(&self.ui.dl, vp, rect, l0, l1, z.thick, z.col);
            drawProjectedLine(&self.ui.dl, vp, rect, r0, r1, z.thick, z.col);
            // Distance crossbar at far end of zone
            drawProjectedLine(&self.ui.dl, vp, rect, l1, r1, 1.5, m.Vec4.init(z.col.x, z.col.y, z.col.z, z.col.w * 0.68));
        }

        // Centerline dashed guide behind the stern
        var cz: f32 = 20.0;
        while (cz < 130.0) : (cz += 14.0) {
            const c0 = mount.mulVec4(m.Vec4.init(0.0, rail_y, cz, 1.0));
            const c1 = mount.mulVec4(m.Vec4.init(0.0, rail_y, cz + 7.5, 1.0));
            drawProjectedLine(
                &self.ui.dl,
                vp,
                rect,
                m.Vec3.init(c0.x, c0.y, c0.z),
                m.Vec3.init(c1.x, c1.y, c1.z),
                1.5,
                m.Vec4.init(0.85, 0.96, 1.0, 0.55),
            );
        }

        // 2. Dynamic Stern Trajectory Prediction Curve (next 7 seconds of current motion)
        const stern_p4 = mount.mulVec4(m.Vec4.init(0.0, 6.0, 18.0, 1.0));
        var tr_pos = m.Vec3.init(stern_p4.x, stern_p4.y, stern_p4.z);
        const ship_vel = self.camera.velocity();
        const backing_speed = -ship_vel.dot(self.camera.hull_fwd);
        const pred_vel = if (backing_speed > 0.4)
            ship_vel
        else
            self.camera.hull_fwd.scale(-10.0).add(self.camera.strafe_velocity);
        for (0..7) |step_i| {
            const next_pos = tr_pos.add(pred_vel.scale(1.0));
            const a = 0.82 - @as(f32, @floatFromInt(step_i)) * 0.09;
            const tr_col = if (backing_speed > 0.4)
                m.Vec4.init(1.0, 0.82, 0.34, a)
            else
                m.Vec4.init(0.45, 0.92, 1.0, a * 0.55);
            drawProjectedLine(&self.ui.dl, vp, rect, tr_pos, next_pos, 2.0, tr_col);
            tr_pos = next_pos;
        }

        // 3. Assigned Bay 3D Wireframe Capture Gate & Approach Centerline Rail
        if (bay_opt) |bay| {
            const offset = if (self.isScene("tau9_space.dfs")) QUINCY_SPACE_POS else m.Vec3.zero;
            const gx = spaceport_mod.DOCK_HOLD_X + offset.x;
            const gy0 = bay.dock.keel_y + offset.y;
            const gy1 = bay.dock.keel_y + 22.0 + offset.y;
            const gz0 = bay.dock.lane_z - 22.0 + offset.z;
            const gz1 = bay.dock.lane_z + 22.0 + offset.z;
            const gate_col = if (in_range and aligned)
                m.Vec4.init(0.25, 1.0, 0.58, 0.95)
            else
                m.Vec4.init(0.28, 0.96, 0.76, 0.72 + 0.22 * pulse);

            const c_bl = m.Vec3.init(gx, gy0, gz0);
            const c_br = m.Vec3.init(gx, gy0, gz1);
            const c_tl = m.Vec3.init(gx, gy1, gz0);
            const c_tr = m.Vec3.init(gx, gy1, gz1);
            drawProjectedLine(&self.ui.dl, vp, rect, c_bl, c_br, 2.4, gate_col);
            drawProjectedLine(&self.ui.dl, vp, rect, c_br, c_tr, 2.4, gate_col);
            drawProjectedLine(&self.ui.dl, vp, rect, c_tr, c_tl, 2.4, gate_col);
            drawProjectedLine(&self.ui.dl, vp, rect, c_tl, c_bl, 2.4, gate_col);

            // Approach centerline beam extending 140m East out from the assigned bay
            const line_start = m.Vec3.init(gx, gy0 + 6.0, bay.dock.lane_z + offset.z);
            const line_end = m.Vec3.init(gx + 140.0, gy0 + 6.0, bay.dock.lane_z + offset.z);
            drawProjectedLine(&self.ui.dl, vp, rect, line_start, line_end, 2.2, m.Vec4.init(0.22, 1.0, 0.65, 0.75));

            // Center target crosshair or off-screen edge guide
            if (projectWorldToRect(vp, bay.keel_center, rect)) |pt| {
                if (rect.contains(pt.x, pt.y)) {
                    const cr = self.ui.theme.px(9.0 + 2.0 * pulse);
                    self.ui.dl.line(pt.x - cr, pt.y, pt.x + cr, pt.y, 1.8, gate_col);
                    self.ui.dl.line(pt.x, pt.y - cr, pt.x, pt.y + cr, 1.8, gate_col);
                    self.ui.dl.circle(pt.x, pt.y, self.ui.theme.px(4.0), m.Vec4.init(gate_col.x, gate_col.y, gate_col.z, 0.30), gate_col, 1.4);
                } else {
                    const edge_lbl = if (pt.x < rect.x) "<< ASSIGNED BAY LEFT" else if (pt.x > rect.x + rect.w) "ASSIGNED BAY RIGHT >>" else if (pt.y < rect.y) "^^ ASSIGNED BAY ABOVE" else "vv ASSIGNED BAY BELOW";
                    const eb = Rect{ .x = rect.x + rect.w * 0.22, .y = rect.y + self.ui.theme.px(32), .w = rect.w * 0.56, .h = self.ui.theme.px(20) };
                    self.ui.dl.roundedRect(eb, m.Vec4.init(0.05, 0.08, 0.10, 0.82), self.ui.theme.px(4), col_amber, 1.1, 0);
                    self.ui.dl.textInRect(atlas, eb, self.ui.theme.px(10.0), edge_lbl, col_amber, .center);
                }
            } else {
                const eb = Rect{ .x = rect.x + rect.w * 0.16, .y = rect.y + self.ui.theme.px(32), .w = rect.w * 0.68, .h = self.ui.theme.px(20) };
                self.ui.dl.roundedRect(eb, m.Vec4.init(0.14, 0.06, 0.04, 0.84), self.ui.theme.px(4), col_amber, 1.2, 0);
                self.ui.dl.textInRect(atlas, eb, self.ui.theme.px(10.0), "BAY IS AHEAD — SWING BOW EAST (+X) TO BACK IN", col_amber, .center);
            }
        }

        // 4. Center camera reticle tick
        const mid_x = rect.x + rect.w * 0.5;
        const mid_y = rect.y + rect.h * 0.5;
        self.ui.dl.line(mid_x - 8, mid_y, mid_x - 3, mid_y, 1.2, m.Vec4.init(1, 1, 1, 0.45));
        self.ui.dl.line(mid_x + 3, mid_y, mid_x + 8, mid_y, 1.2, m.Vec4.init(1, 1, 1, 0.45));
        self.ui.dl.line(mid_x, mid_y - 8, mid_x, mid_y - 3, 1.2, m.Vec4.init(1, 1, 1, 0.45));
        self.ui.dl.line(mid_x, mid_y + 3, mid_x, mid_y + 8, 1.2, m.Vec4.init(1, 1, 1, 0.45));

        // 5. Top Translucent Header Bar
        const hdr_h = self.ui.theme.px(24);
        const hdr = Rect{ .x = rect.x, .y = rect.y, .w = rect.w, .h = hdr_h };
        self.ui.dl.roundedRect(hdr, m.Vec4.init(0.03, 0.05, 0.08, 0.78), 0, m.Vec4{}, 0, 0);

        var title_buf: [72]u8 = undefined;
        const title_s = if (bay_opt) |bay|
            std.fmt.bufPrint(&title_buf, "REAR CAM 108°  •  BAY {d:0>2} ({s}-{s})", .{ bay.dock.bayNumber(), bay.dock.deckLabel(), bay.dock.laneLabel() }) catch "REAR CAM 108°"
        else
            "REAR CAM 108°  •  STERN OPTICS";
        self.ui.dl.text(atlas, hdr.x + self.ui.theme.px(8), hdr.y + self.ui.theme.px(6), self.ui.theme.px(10.5), title_s, col_cyan);

        const status_s: []const u8 = if (self.spaceport.wrong_bay_alert_sec > 0.0)
            "WRONG BAY REJECTED!"
        else if (self.spaceport.nose_in_alert_sec > 0.0)
            "NOSE-IN REJECTED! NO 180"
        else if (in_range and aligned)
            "IN CATCH RANGE • ARMS READY"
        else if (bay_opt != null and !aligned)
            "TURN BOW EAST (+X)"
        else
            "ALIGNED • BACK IN [Q]";
        const st_w = atlas.measureWidth(status_s, self.ui.theme.px(10.0));
        self.ui.dl.text(atlas, hdr.x + hdr.w - st_w - self.ui.theme.px(8), hdr.y + self.ui.theme.px(6.5), self.ui.theme.px(10.0), status_s, frame_col);

        // 6. Bottom Translucent Telemetry Strip (Distance to Arms, Lat/Vert Offset, Reverse Thruster Bar, Sonar Pulse)
        const ftr_h = self.ui.theme.px(32);
        const ftr = Rect{ .x = rect.x, .y = rect.y + rect.h - ftr_h, .w = rect.w, .h = ftr_h };
        self.ui.dl.roundedRect(ftr, m.Vec4.init(0.03, 0.05, 0.08, 0.80), 0, m.Vec4{}, 0, 0);

        if (bay_opt) |bay| {
            var dist_buf: [64]u8 = undefined;
            const dist_s = if (in_range)
                std.fmt.bufPrint(&dist_buf, "ARMS LOCK ZONE ({d:.0}m)", .{dist}) catch "IN RANGE"
            else
                std.fmt.bufPrint(&dist_buf, "TO CATCH: {d:.0}m  ({d:.0}m)", .{ dist_to_catch, dist }) catch "TO CATCH";
            self.ui.dl.text(atlas, ftr.x + self.ui.theme.px(8), ftr.y + self.ui.theme.px(4), self.ui.theme.px(10.0), dist_s, if (in_range) col_green else col_cyan);

            // Lateral & vertical offset relative to the assigned bay centerline
            const delta_bay = bay.hold_eye.sub(ship_eye);
            const lat_err = delta_bay.dot(bcam.right);
            const vert_err = delta_bay.dot(bcam.up);
            var off_buf: [64]u8 = undefined;
            const lat_dir: []const u8 = if (@abs(lat_err) < 2.5) "OK" else if (lat_err > 0) "R" else "L";
            const vert_dir: []const u8 = if (@abs(vert_err) < 2.5) "OK" else if (vert_err > 0) "UP" else "DN";
            const off_s = std.fmt.bufPrint(&off_buf, "LAT {d:.0}m {s}  VERT {d:.0}m {s}", .{ @abs(lat_err), lat_dir, @abs(vert_err), vert_dir }) catch "OFFSET";
            const off_col = if (@abs(lat_err) < 5.0 and @abs(vert_err) < 5.0) col_green else col_amber;
            self.ui.dl.text(atlas, ftr.x + self.ui.theme.px(8), ftr.y + self.ui.theme.px(17), self.ui.theme.px(9.5), off_s, off_col);
        } else {
            self.ui.dl.text(atlas, ftr.x + self.ui.theme.px(8), ftr.y + self.ui.theme.px(10), self.ui.theme.px(10.0), "HOLD [Q] REVERSE • [Z/C] STRAFE • [2/X] VERT", col_cyan);
        }

        // Reverse Thruster Bar (`RETRO [Q]`)
        const retro_lvl = m.clamp(@max(self.camera.retro_jet, @max(-self.camera.throttle * 2.2, 0.0)), 0.0, 1.0);
        const bar_w = self.ui.theme.px(92);
        const bar_h = self.ui.theme.px(8);
        const bar_x = ftr.x + ftr.w - self.ui.theme.px(154);
        const bar_y = ftr.y + self.ui.theme.px(18);
        self.ui.dl.text(atlas, bar_x, ftr.y + self.ui.theme.px(4), self.ui.theme.px(9.5), "RETRO [Q]", if (retro_lvl > 0.05) col_amber else m.Vec4.init(0.65, 0.72, 0.78, 0.8));
        self.ui.dl.roundedRect(.{ .x = bar_x, .y = bar_y, .w = bar_w, .h = bar_h }, m.Vec4.init(0.12, 0.14, 0.18, 0.9), 3, m.Vec4.init(0.45, 0.50, 0.56, 0.6), 1.0, 0);
        if (retro_lvl > 0.01) {
            self.ui.dl.roundedRect(.{ .x = bar_x, .y = bar_y, .w = bar_w * retro_lvl, .h = bar_h }, m.Vec4.init(1.0, 0.56, 0.16, 0.96), 3, m.Vec4{}, 0, 0);
        }

        // Pulsing Audio Sonar Indicator
        const sn_x = ftr.x + ftr.w - self.ui.theme.px(52);
        const sn_col = if (self.backup_sonar_pulse > 0.05)
            m.Vec4.init(0.28, 1.0, 0.62, 0.45 + 0.55 * self.backup_sonar_pulse)
        else
            m.Vec4.init(0.48, 0.58, 0.66, 0.55);
        self.ui.dl.text(atlas, sn_x, ftr.y + self.ui.theme.px(4), self.ui.theme.px(9.0), "SONAR", sn_col);
        for (0..4) |bi| {
            const bh = self.ui.theme.px(4.0 + @as(f32, @floatFromInt(bi)) * 2.5);
            const active_bar = self.backup_sonar_pulse > (@as(f32, @floatFromInt(bi)) * 0.22);
            const bc = if (active_bar) col_green else m.Vec4.init(0.28, 0.34, 0.40, 0.55);
            self.ui.dl.roundedRect(.{
                .x = sn_x + @as(f32, @floatFromInt(bi)) * self.ui.theme.px(8.5),
                .y = ftr.y + self.ui.theme.px(28) - bh,
                .w = self.ui.theme.px(5.5),
                .h = bh,
            }, bc, 1.5, m.Vec4{}, 0, 0);
        }

        self.ui.dl.popClip();

        // Crisp outer monitor border around the entire live video PiP
        self.ui.dl.roundedRect(rect, m.Vec4.init(0, 0, 0, 0), self.ui.theme.px(4), frame_col, 2.2, 0);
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

    fn drawFuelDroneCutsceneHud(self: *App, atlas: *const FontAtlas) void {
        const ap = self.fuel_drone.animParams();
        const top_h = self.ui.theme.px(48);
        const bot_h = self.ui.theme.px(100);
        const pad = self.ui.theme.px(20);
        const bar_bg = m.Vec4.init(0.03, 0.045, 0.065, 0.86);
        const line_col = m.Vec4.init(0.24, 0.86, 1.0, 0.36);

        // Cinematic letterbox bars
        self.ui.dl.roundedRect(.{ .x = 0, .y = 0, .w = self.logical_w, .h = top_h }, bar_bg, 0.0, m.Vec4{}, 0.0, 0.0);
        self.ui.dl.roundedRect(.{ .x = 0, .y = top_h - 1.5, .w = self.logical_w, .h = 1.5 }, line_col, 0.0, m.Vec4{}, 0.0, 0.0);
        self.ui.dl.roundedRect(.{ .x = 0, .y = self.logical_h - bot_h, .w = self.logical_w, .h = bot_h }, bar_bg, 0.0, m.Vec4{}, 0.0, 0.0);
        self.ui.dl.roundedRect(.{ .x = 0, .y = self.logical_h - bot_h, .w = self.logical_w, .h = 1.5 }, line_col, 0.0, m.Vec4{}, 0.0, 0.0);

        // Top bar title + phase badge
        const phase_tag: []const u8 = switch (ap.phase) {
            .approach => "STAGE 1/4  •  DRONE APPROACH",
            .connect => if (ap.clamp_lock >= 0.5) "STAGE 2/4  •  UMBILICAL LOCKED" else "STAGE 2/4  •  CONNECTING HOSE",
            .flow_exterior => "STAGE 3/4  •  DEUTERIUM FLOWING",
            .flow_cockpit => if (ap.done >= 0.5) "STAGE 3/4  •  TRANSFER COMPLETE" else "STAGE 3/4  •  TANK PRESSURIZING",
            .depart => "STAGE 4/4  •  DRONE DEPARTING",
        };
        self.ui.dl.textInRect(
            atlas,
            .{ .x = pad, .y = 0, .w = self.logical_w * 0.55, .h = top_h },
            self.ui.theme.px(13),
            ap.banner_title,
            m.Vec4.init(0.32, 0.92, 1.0, 1.0),
            .left,
        );
        self.ui.dl.textInRect(
            atlas,
            .{ .x = self.logical_w * 0.45, .y = 0, .w = self.logical_w * 0.55 - pad, .h = top_h },
            self.ui.theme.px(11.5),
            phase_tag,
            if (ap.done >= 0.5)
                m.Vec4.init(0.32, 0.96, 0.56, 1.0)
            else if (ap.flow > 0.1)
                m.Vec4.init(0.32, 0.92, 1.0, 1.0)
            else
                self.ui.theme.accent,
            .right,
        );

        // Bottom bar: Live animated skiff fuel gauge + phase subtitle
        const bot_y = self.logical_h - bot_h;
        const gauge_w = @min(self.logical_w - pad * 2.0, self.ui.theme.px(440));
        const gauge_x = (self.logical_w - gauge_w) * 0.5;
        const cur_fuel = m.clamp(self.fuel_drone.current_fuel, 0.0, 1.0);
        const tgt_fuel = m.clamp(self.fuel_drone.target_fuel, 0.0, 1.0);
        const is_flowing = ap.flow > 0.1 and cur_fuel < tgt_fuel - 0.002;

        var pct_buf: [64]u8 = undefined;
        const pct_s = std.fmt.bufPrint(
            &pct_buf,
            "FUEL  {d:.0}%  ->  {d:.0}%",
            .{ cur_fuel * 100.0, tgt_fuel * 100.0 },
        ) catch "FUEL";
        self.ui.dl.text(
            atlas,
            gauge_x,
            bot_y + self.ui.theme.px(12),
            self.ui.theme.px(11.5),
            if (is_flowing) "SKIFF DEUTERIUM TANK  •  FLOWING" else if (ap.done >= 0.5) "SKIFF DEUTERIUM TANK  •  FUELED" else "SKIFF DEUTERIUM TANK",
            if (is_flowing)
                m.Vec4.init(0.35, 0.94, 1.0, 1.0)
            else if (ap.done >= 0.5)
                m.Vec4.init(0.34, 0.96, 0.56, 1.0)
            else
                self.ui.theme.text_muted,
        );
        self.ui.dl.textInRect(
            atlas,
            .{ .x = gauge_x, .y = bot_y + self.ui.theme.px(10), .w = gauge_w, .h = self.ui.theme.px(18) },
            self.ui.theme.px(12.5),
            pct_s,
            if (cur_fuel <= 0.02) self.ui.theme.danger else if (ap.done >= 0.5) m.Vec4.init(0.34, 0.96, 0.56, 1.0) else m.Vec4.init(0.35, 0.94, 1.0, 1.0),
            .right,
        );

        const bar_y = bot_y + self.ui.theme.px(34);
        const bar_h = self.ui.theme.px(16);
        self.ui.dl.roundedRect(
            .{ .x = gauge_x, .y = bar_y, .w = gauge_w, .h = bar_h },
            m.Vec4.init(0.08, 0.11, 0.15, 0.95),
            bar_h * 0.5,
            m.Vec4.init(0.32, 0.78, 0.92, 0.45),
            1.2,
            4.0,
        );
        if (cur_fuel > 0.004) {
            const fill_col = if (ap.done >= 0.5)
                m.Vec4.init(0.26, 0.90, 0.54, 1.0)
            else if (is_flowing)
                m.Vec4.init(0.24, 0.88, 1.0, 1.0)
            else
                self.ui.theme.accent;
            self.ui.dl.roundedRect(
                .{ .x = gauge_x + 2.0, .y = bar_y + 2.0, .w = @max((gauge_w - 4.0) * cur_fuel, bar_h - 4.0), .h = bar_h - 4.0 },
                fill_col,
                (bar_h - 4.0) * 0.5,
                m.Vec4{},
                0.0,
                0.0,
            );
        }
        // Subtle target-level tick marker on the gauge bar
        const tick_x = gauge_x + m.clamp(tgt_fuel, 0.02, 0.99) * gauge_w;
        self.ui.dl.roundedRect(
            .{ .x = tick_x - 1.5, .y = bar_y - 2.0, .w = 3.0, .h = bar_h + 4.0 },
            m.Vec4.init(1.0, 0.96, 0.84, 0.90),
            1.5,
            m.Vec4{},
            0.0,
            0.0,
        );

        self.ui.dl.textInRect(
            atlas,
            .{ .x = pad, .y = bot_y + self.ui.theme.px(60), .w = self.logical_w - pad * 2.0, .h = self.ui.theme.px(24) },
            self.ui.theme.px(12.5),
            ap.banner_subtitle,
            self.ui.theme.text,
            .center,
        );

        if (self.fuel_drone.canSkip()) {
            self.ui.dl.textInRect(
                atlas,
                .{ .x = self.logical_w - self.ui.theme.px(180) - pad, .y = bot_y + self.ui.theme.px(60), .w = self.ui.theme.px(180), .h = self.ui.theme.px(24) },
                self.ui.theme.px(11),
                "[SPACE / ESC] Skip",
                self.ui.theme.text_muted,
                .right,
            );
        }
    }

    fn buildUi(self: *App) void {
        const atlas = &(self.font_atlas orelse return);
        self.ui.beginFrame(self.logical_w, self.logical_h);
        const margin = self.ui.theme.px(14);

        if (self.fuel_drone.active) {
            self.hovered_control_idx = null;
            self.hovered_item = null;
            self.tablet.clearPointer();
            self.drawFuelDroneCutsceneHud(atlas);
            self.ui.endFrame();
            return;
        }

        // Floating 3D Door / Computer / Tech Controls (when not in transition, place mode, or modal overlay)
        if (self.transition == null and !self.train_death_active and !self.overlay_open and !self.inventory_open and !self.place_mode and !self.show_help_modal and self.active_computer_idx == null and !self.isTabletFullView()) {
            self.refreshControlScope();
            if (self.activeScene()) |sc| {
                const ctrls = self.activeControls();
                if (ctrls.len > 0) {
                    const p = self.probeCoords();
                    const proto_target = protocol_mod.activeProtocolControlIdx(sc, &self.state);
                    self.hovered_control_idx = transition_mod.drawFloatingControlsEx(
                        &self.ui,
                        atlas,
                        ctrls,
                        self.renderCameraBasis(),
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
            self.drawWorldItemMarkers(atlas);
        } else {
            self.hovered_control_idx = null;
            self.hovered_item = null;
            if (self.place_mode and self.transition == null and !self.overlay_open and !self.inventory_open and !self.show_help_modal and self.active_computer_idx == null and !self.isTabletFullView()) {
                self.drawPlacementOutline(atlas);
            }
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
                    self.persistUiVisibility();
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
                if (self.ui.button(atlas, "view_1st", .{ .x = x, .y = y, .w = vw, .h = self.ui.theme.px(30) }, "First Person (V)", self.settings.view == .first_person)) {
                    self.settings.view = .first_person;
                    self.persistSettings();
                    self.persistSave();
                }
                if (self.ui.button(atlas, "view_3rd", .{ .x = x + vw + self.ui.theme.px(8), .y = y, .w = vw, .h = self.ui.theme.px(30) }, "Third Person (V)", self.settings.view == .third_person)) {
                    self.settings.view = .third_person;
                    self.persistSettings();
                    self.persistSave();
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
                    self.persistUiVisibility();
                    self.setOverlayOpen(false);
                }

                y = sheet.y + sheet.h - self.ui.theme.px(74);
                self.ui.dl.text(atlas, x, y, self.ui.theme.px(11), "CAMERA MODE", self.ui.theme.text_muted);
                y += self.ui.theme.px(18);
                if (self.inSkiff()) {
                    const bw2 = (w - self.ui.theme.px(8)) * 0.5;
                    if (self.ui.button(atlas, "cm_skiff_1p", .{ .x = x, .y = y, .w = bw2, .h = self.ui.theme.px(30) }, "Cockpit (1P)", self.settings.view == .first_person)) {
                        self.settings.view = .first_person;
                        self.persistSettings();
                        self.persistSave();
                    }
                    if (self.ui.button(atlas, "cm_skiff_3p", .{ .x = x + bw2 + self.ui.theme.px(8), .y = y, .w = bw2, .h = self.ui.theme.px(30) }, "Chaser (3P)", self.settings.view == .third_person)) {
                        self.settings.view = .third_person;
                        self.persistSettings();
                        self.persistSave();
                    }
                } else {
                    const bw = (w - self.ui.theme.px(12)) / 3.0;
                    const grounded = self.camera.primaryGroundedMode();
                    if (self.ui.button(atlas, "cm_seat", .{ .x = x, .y = y, .w = bw, .h = self.ui.theme.px(30) }, grounded.label(), self.camera.active_mode.isGrounded())) {
                        self.camera.setMode(grounded);
                    }
                    if (self.ui.button(atlas, "cm_fly", .{ .x = x + bw + self.ui.theme.px(6), .y = y, .w = bw, .h = self.ui.theme.px(30) }, "Roam", self.camera.active_mode == .fly)) {
                        if (self.inSubwayCar()) {
                            self.showToast("Inside maglev train — exit only through the open doors at a station");
                        } else {
                            self.camera.setMode(.fly);
                        }
                    }
                    if (self.ui.button(atlas, "cm_orb", .{ .x = x + (bw + self.ui.theme.px(6)) * 2, .y = y, .w = bw, .h = self.ui.theme.px(30) }, "Orbit", self.camera.active_mode == .orbit)) {
                        if (self.inSubwayCar()) {
                            self.showToast("Inside maglev train — exit only through the open doors at a station");
                        } else {
                            self.camera.setMode(.orbit);
                        }
                    }
                }
            }
        }

        // Fuel / speed / reverse / view HUD while boarded or in vehicle / space
        if (self.transition == null and (self.camera.active_mode == .vehicle or self.state.get(vehicle_mod.BOARDED_VAR) >= 0.5)) {
            const fuel = self.state.getOrDefault(vehicle_mod.FUEL_VAR, vehicle_mod.START_FUEL);
            const credits = self.state.getOrDefault(vehicle_mod.CREDITS_VAR, vehicle_mod.START_CREDITS);
            const spd = self.camera.velocity().len();
            const is_rev = self.camera.throttle < -0.01 or self.camera.airspeed < -0.25;
            const strafe_burn = self.state.getOrDefault("skiff_strafe_burn", 0.0);
            var fuel_buf: [96]u8 = undefined;
            const fuel_s = if (is_rev)
                std.fmt.bufPrint(&fuel_buf, "REV {d:.0} m/s  •  FUEL {d:.0}%  •  CR {d:.0}", .{ @abs(spd), fuel * 100.0, credits }) catch "FUEL"
            else
                std.fmt.bufPrint(&fuel_buf, "SPD {d:.0} m/s  •  FUEL {d:.0}%  •  CR {d:.0}", .{ @max(spd, 0.0), fuel * 100.0, credits }) catch "FUEL";
            const hud_w = self.ui.theme.px(252);
            const view_w = self.ui.theme.px(98);
            const is_dread = self.camera.craft_class == .dreadnaught;
            const dread_bay = self.assignedBayWorldPos();
            const approach_hud = (self.camera.active_mode == .vehicle and self.isScene("tau9_space.dfs")) or (is_dread and dread_bay != null);
            const show_hull_damage = self.camera.craft_class == .skiff;
            const hud_h = if (approach_hud and show_hull_damage)
                self.ui.theme.px(66)
            else if (approach_hud or show_hull_damage)
                self.ui.theme.px(50)
            else
                self.ui.theme.px(34);
            const hud = Rect{ .x = self.logical_w - margin - hud_w, .y = margin, .w = hud_w, .h = hud_h };
            self.ui.panel(hud, self.ui.theme.px(8), true);
            const col = if (fuel < vehicle_mod.LOW_FUEL)
                self.ui.theme.danger
            else if (is_rev)
                self.ui.theme.accent
            else
                self.ui.theme.text;
            self.ui.dl.text(atlas, hud.x + self.ui.theme.px(10), hud.y + self.ui.theme.px(9), self.ui.theme.px(11.5), fuel_s, col);
            if (strafe_burn > 0.01) {
                self.ui.dl.text(atlas, hud.x + hud.w - self.ui.theme.px(64), hud.y + self.ui.theme.px(9), self.ui.theme.px(10.0), "BURN", self.ui.theme.accent);
            }
            if (show_hull_damage) {
                var damage_buf: [40]u8 = undefined;
                const damage_s = std.fmt.bufPrint(&damage_buf, "HULL DAMAGE  {d:.0}%", .{self.skiff_damage}) catch "HULL DAMAGE";
                const damage_col = if (self.skiff_damage >= 60.0)
                    self.ui.theme.danger
                else if (self.skiff_damage > 0.0)
                    self.ui.theme.accent
                else
                    self.ui.theme.text_muted;
                self.ui.dl.text(atlas, hud.x + self.ui.theme.px(10), hud.y + self.ui.theme.px(27), self.ui.theme.px(10.5), damage_s, damage_col);
            }
            if (approach_hud) {
                const app_y = if (show_hull_damage) hud.y + self.ui.theme.px(46) else hud.y + self.ui.theme.px(28);
                var approach_buf: [64]u8 = undefined;
                const approach_s = if (dread_bay) |bay|
                    std.fmt.bufPrint(
                        &approach_buf,
                        "ASSIGNED BAY {d:0>2} ({s}-{s})  •  {d:.0} m",
                        .{ bay.dock.bayNumber(), bay.dock.deckLabel(), bay.dock.laneLabel(), self.skiffAnchorEye().sub(bay.hold_eye).len() },
                    ) catch "ASSIGNED BAY"
                else
                    std.fmt.bufPrint(
                        &approach_buf,
                        "QTP APRON BEACON  {d:.0} m  •  cyan ring",
                        .{self.state.getOrDefault("skiff_beacon_dist", 0.0)},
                    ) catch "QTP APRON BEACON";
                self.ui.dl.text(atlas, hud.x + self.ui.theme.px(10), app_y, self.ui.theme.px(10.0), approach_s, self.ui.theme.accent);
            }

            const vr = Rect{ .x = hud.x - self.ui.theme.px(8) - view_w, .y = margin, .w = view_w, .h = hud_h };
            const third_person = self.crash_active or self.settings.view == .third_person;
            const v_lbl = if (third_person) "Chaser (V)" else "Cockpit (V)";
            if (!self.crash_active and self.ui.button(atlas, "hud_skiff_view", vr, v_lbl, third_person)) {
                self.toggleViewPerspective();
            }
            if (is_dread and self.camera.active_mode == .vehicle and !self.camera.cockpit_locked) {
                const br_btn = Rect{ .x = vr.x, .y = vr.y + vr.h + self.ui.theme.px(6), .w = view_w, .h = self.ui.theme.px(28) };
                if (self.ui.button(atlas, "hud_backup_cam", br_btn, "Rear Cam (B)", self.shouldShowBackupCam())) {
                    self.toggleBackupCam();
                }
            }
        }

        // Dreadnaught Assigned Bay 3D Cockpit Reticle & Wide-Angle Virtual Backup Camera Smart Guides
        self.drawCockpitAssignedBayMarker(atlas);
        self.drawBackupCameraOverlay(atlas);

        // Persistent Quincy ground/subway guide selected on the tablet's map.
        if (self.transition == null and self.isScene("quincy_hub.dfs") and !self.inSkiff() and
            (self.camera.active_mode == .walk or self.camera.active_mode == .seated))
        {
            const route_id: u8 = @intFromFloat(m.clamp(self.state.getOrDefault("qtp_route", 0.0), 0.0, 6.0));
            const job_beacon = jobs_mod.activeBeacon(&self.state);
            const here = self.camera.cur_pose.pos;
            if (qtpRouteTarget(route_id, here, self.camera.seated_ctrl.floor_y < -2.5, spaceport_mod.SCHEDULED_SHIP_SLOT, job_beacon)) |goal| {
                const dx = goal.x - here.x;
                const dz = goal.z - here.z;
                const vertical: []const u8 = if (dz < -4.0) "N" else if (dz > 4.0) "S" else "";
                const horizontal: []const u8 = if (dx > 4.0) "E" else if (dx < -4.0) "W" else "";
                const direction = if (vertical.len == 0 and horizontal.len == 0)
                    "HERE"
                else if (vertical.len == 0)
                    horizontal
                else if (horizontal.len == 0)
                    vertical
                else if (vertical[0] == 'N')
                    (if (horizontal[0] == 'E') "NE" else "NW")
                else
                    (if (horizontal[0] == 'E') "SE" else "SW");
                const distance = std.math.hypot(dx, dz);
                var line_buf: [96]u8 = undefined;
                const line = std.fmt.bufPrint(&line_buf, "{s}  {d:.0} m  {s}", .{ goal.label, distance, direction }) catch "QTP CITY ROUTE";
                const has_dispatch = route_id == 2;
                const has_job_card = route_id == 6 and job_beacon != null;
                const card_h = if (has_dispatch or has_job_card) self.ui.theme.px(60) else self.ui.theme.px(42);
                const card = Rect{ .x = margin, .y = margin + self.ui.theme.px(42), .w = self.ui.theme.px(400), .h = card_h };
                self.ui.panel(card, self.ui.theme.px(7), true);
                var hdr_buf: [80]u8 = undefined;
                const hdr = if (has_job_card) blk: {
                    const jb = job_beacon.?;
                    break :blk std.fmt.bufPrint(&hdr_buf, "JOB BEACON • {s} (+{d} CR) • STEP {d}/{d}", .{
                        jb.job_short_title,
                        jb.payout,
                        jb.leg,
                        jb.total_legs,
                    }) catch "JOB BEACON • TABLET MAP [T]";
                } else "QTP CITY GUIDE  •  TABLET MAP TO CHANGE ROUTE";
                self.ui.dl.text(atlas, card.x + self.ui.theme.px(10), card.y + self.ui.theme.px(7), self.ui.theme.px(10.5), hdr, self.ui.theme.accent);
                self.ui.dl.text(atlas, card.x + self.ui.theme.px(10), card.y + self.ui.theme.px(23), self.ui.theme.px(12.0), line, self.ui.theme.text);
                if (has_job_card) {
                    const jb = job_beacon.?;
                    self.ui.dl.text(atlas, card.x + self.ui.theme.px(10), card.y + self.ui.theme.px(42), self.ui.theme.px(10.0), jb.step_text, self.ui.theme.accent);
                } else if (has_dispatch) {
                    var call_buf: [96]u8 = undefined;
                    const call_line = if (self.state.getOrDefault("sp_dispatch_rolling", 0.0) >= 0.5)
                        "TNS IRONCLAD • BERTH 06 • NOW MOVING TO ROBOT ARMS"
                    else if (self.spaceport.dispatch_block == spaceport_mod.DispatchBlock.no_clear_dock)
                        "DEPARTURE HELD • NO CLEAR ROBOT ARM"
                    else if (self.spaceport.dispatch_block == spaceport_mod.DispatchBlock.need_two_clear_docks)
                        "DEPARTURE HELD • CLEAR TWO ARMS FOR LANE REORDER"
                    else blk: {
                        const eta = @as(u32, @intFromFloat(@max(self.spaceport.next_departure_sec, 0.0)));
                        break :blk std.fmt.bufPrint(
                            &call_buf,
                            "NEXT CALL: TNS IRONCLAD • BERTH 06 • T-{d}m {d}s",
                            .{ eta / 60, eta % 60 },
                        ) catch "NEXT CALL: TNS IRONCLAD • BERTH 06";
                    };
                    self.ui.dl.text(atlas, card.x + self.ui.theme.px(10), card.y + self.ui.theme.px(42), self.ui.theme.px(10.0), call_line, self.ui.theme.accent);
                }
            }
        }

        // The scheduled cartridge ship keeps its live boarding/departure call visible
        // on the bridge until the pilot rolls it to the arm.
        if (self.transition == null and self.inSkiff() and self.camera.craft_class == .dreadnaught and
            self.spaceport.active_cartridge_slot != null and
            self.spaceport.active_cartridge_slot.? == spaceport_mod.SCHEDULED_SHIP_SLOT - 1)
        {
            const eta = @as(u32, @intFromFloat(@max(self.spaceport.next_departure_sec, 0.0)));
            var call_buf: [96]u8 = undefined;
            const call_line = if (self.spaceport.capture_active or
                (self.spaceport.held_dock != null and !self.spaceport.in_warehouse_bay))
                "ROBOT ARM SEQUENCE • HULL HELD / ALIGNING"
            else
                std.fmt.bufPrint(&call_buf, "BOARDING CALL IN T-{d}m {d}s • E TO ROLL", .{ eta / 60, eta % 60 }) catch "BOARDING CALL";
            const card = Rect{
                .x = margin,
                .y = self.logical_h - self.ui.theme.px(62),
                .w = self.ui.theme.px(410),
                .h = self.ui.theme.px(48),
            };
            self.ui.panel(card, self.ui.theme.px(8), true);
            self.ui.dl.text(atlas, card.x + self.ui.theme.px(10), card.y + self.ui.theme.px(7), self.ui.theme.px(10.0), "TNS IRONCLAD • LOWER L1 / LANE C / BERTH 06", self.ui.theme.accent);
            self.ui.dl.text(atlas, card.x + self.ui.theme.px(10), card.y + self.ui.theme.px(25), self.ui.theme.px(11.0), call_line, self.ui.theme.text);
        }

        if (self.camera.seated_ctrl.fall_stun_sec > 0.0) {
            const stun_w = self.ui.theme.px(276);
            const stun_h = self.ui.theme.px(42);
            const stun = Rect{
                .x = (self.logical_w - stun_w) * 0.5,
                .y = self.logical_h * 0.62,
                .w = stun_w,
                .h = stun_h,
            };
            self.ui.panel(stun, self.ui.theme.px(8), true);
            self.ui.dl.textInRect(
                atlas,
                stun.inset(self.ui.theme.px(8)),
                self.ui.theme.px(12.0),
                "STUNNED • CATCH YOUR BREATH, THEN KEEP WALKING",
                self.ui.theme.accent,
                .center,
            );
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
            const mode_lbl = if (self.inSkiff())
                (if (self.settings.view == .third_person) "Chaser 3P (V)" else "Cockpit 1P (V)")
            else
                (std.fmt.bufPrint(&mode_lbl_buf, "{s} (Tab)", .{self.camera.modeName()}) catch "Seated");
            const mw = self.ui.theme.px(116);
            if (self.ui.button(atlas, "hud_mode", .{ .x = bx, .y = by, .w = mw, .h = bh }, mode_lbl, true)) {
                if (self.inSkiff()) {
                    self.toggleViewPerspective();
                } else if (self.inSubwayCar()) {
                    self.showToast("Inside maglev train — exit only through the open doors at a station");
                } else {
                    self.camera.cycleMode();
                }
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
                self.persistUiVisibility();
            }

            const tab_w = self.ui.theme.px(92);
            const tab_r = Rect{ .x = guide_r.x - self.ui.theme.px(6) - tab_w, .y = by, .w = tab_w, .h = bh };
            const tab_lbl = if (self.tablet.loaded) "Tablet (T)" else "Load Pad (T)";
            if (self.ui.button(atlas, "hud_tablet", tab_r, tab_lbl, self.tablet.loaded)) {
                const now_on = self.tablet.toggleLoaded();
                self.persistUiVisibility();
                self.showToast(if (now_on) "Floating Tablet Loaded" else "Floating Tablet Dismissed");
            }

            const pack_w = self.ui.theme.px(86);
            const pack_r = Rect{ .x = tab_r.x - self.ui.theme.px(6) - pack_w, .y = by, .w = pack_w, .h = bh };
            var pack_lbl_buf: [32]u8 = undefined;
            const carried_n = self.inventory.carriedCount();
            const pack_lbl = if (carried_n > 0)
                (std.fmt.bufPrint(&pack_lbl_buf, "Pack {d} (I)", .{carried_n}) catch "Pack (I)")
            else
                "Pack (I)";
            if (self.ui.button(atlas, "hud_pack", pack_r, pack_lbl, self.inventory_open or self.inventory.equippedIndex() != null)) {
                self.setInventoryOpen(!self.inventory_open);
            }

            var stat_buf: [64]u8 = undefined;
            const avg_g = self.perf.avgGpuMs();
            const stat_s = std.fmt.bufPrint(&stat_buf, "GPU {d:.2}ms", .{avg_g}) catch "";
            const stat_r = Rect{ .x = bx, .y = bar.y, .w = pack_r.x - bx - self.ui.theme.px(8), .h = bar.h };
            if (stat_r.w > self.ui.theme.px(56)) {
                self.ui.dl.textInRect(atlas, stat_r, self.ui.theme.px(11), stat_s, self.ui.theme.text_muted, .right);
            }
        }

        // Equipped Item HUD Pill & Inventory Pack Overlay (I)
        if (self.transition == null and self.active_computer_idx == null and !self.isTabletFullView()) {
            if (!self.inventory_open and !self.overlay_open and !self.show_help_modal) {
                self.drawEquippedItemHud(atlas, margin);
            }
            if (self.inventory_open) {
                self.drawInventoryOverlay(atlas, margin);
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
                .dismissed => {
                    self.persistUiVisibility();
                    self.showToast("Floating Tablet Dismissed (Press T or Load Pad to restore)");
                },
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
            const mh = self.ui.theme.px(392);
            const mr = Rect{ .x = (self.logical_w - mw) * 0.5, .y = (self.logical_h - mh) * 0.5, .w = mw, .h = mh };
            self.ui.panel(mr, self.ui.theme.px(14), false);

            var hy = mr.y + self.ui.theme.px(16);
            const hx = mr.x + self.ui.theme.px(20);
            self.ui.dl.text(atlas, hx, hy, self.ui.theme.px(13.5), "SPACE WORKSTATION CONTROLS", self.ui.theme.accent);
            hy += self.ui.theme.px(26);

            const help_rows = [_][2][]const u8{
                .{ "Space / Click", "Use station, enter door, or pick up custom 3D item" },
                .{ "I  •  U  •  P  •  B", "Inventory  •  Use  •  Place on surface  •  Drop" },
                .{ "1 – 4 (in Computer)", "Run terminal command  •  Esc to step away" },
                .{ "G  •  T", "Toggle Room Guide  •  Load/Dismiss Floating Tablet" },
                .{ "Left Drag / Arrows", "Look around 360°" },
                .{ "Scroll Wheel", "Lean in to read screens / Zoom" },
                .{ "1 – 5", "Quick-glance room stations & doors" },
                .{ "6 / O  •  Tab / V", "Orbit camera  •  Cycle Mode  •  1st/3rd Person View" },
                .{ "W A S D + Q E", "Walk floor / Scoot in chair (Shift sprint)" },
                .{ "Space", "Jump (walk)  •  Boost (fly / skiff)" },
                .{ "In the skiff", "W/S pitch, A/D roll, E/Q throttle, 2/X up/down, Z/C left/right, B rear cam (Dreadnaught), P autopilot." },
                .{ "L  •  R / Home", "Pointer lock  •  Return to anchor" },
                .{ "Esc  •  F3", "Pause / Resume  •  Perf HUD" },
            };
            for (help_rows) |row| {
                self.ui.dl.text(atlas, hx, hy, self.ui.theme.px(11.2), row[0], self.ui.theme.text);
                self.ui.dl.text(atlas, hx + self.ui.theme.px(172), hy, self.ui.theme.px(11.2), row[1], self.ui.theme.text_muted);
                hy += self.ui.theme.px(22);
            }
        }

        if (self.crash_active) {
            const min_dim = @min(self.logical_w, self.logical_h);
            const center_x = self.logical_w * 0.5;
            const center_y = self.logical_h * 0.46;
            const blast_t = 1.0 - m.clamp(self.crash_timer / @max(self.crash_duration, 0.01), 0.0, 1.0);
            const blast_fade = 1.0 - m.smoothstep(0.42, 0.92, blast_t);
            const blast_expand = m.smoothstep(0.0, 0.20, blast_t);
            const blast_radius = min_dim * (0.20 + 0.075 * self.crash_explosion_energy) * (0.55 + 0.75 * blast_expand);
            const blast_alpha = m.clamp(blast_fade * (0.55 + 0.35 * self.crash_explosion_energy), 0.0, 1.0);
            self.ui.dl.circle(
                center_x,
                center_y,
                blast_radius,
                m.Vec4.init(0.95, 0.16, 0.025, blast_alpha * 0.16),
                m.Vec4.init(1.0, 0.38, 0.06, blast_alpha * 0.92),
                self.ui.theme.px(3.0),
            );
            self.ui.dl.circle(
                center_x,
                center_y,
                blast_radius * 0.58,
                m.Vec4.init(1.0, 0.52, 0.10, blast_alpha * 0.30),
                m.Vec4.init(1.0, 0.82, 0.28, blast_alpha * 0.75),
                self.ui.theme.px(1.5),
            );
            self.ui.dl.circle(
                center_x,
                center_y,
                blast_radius * 0.23,
                m.Vec4.init(1.0, 0.90, 0.58, blast_alpha * 0.48),
                m.Vec4.init(1.0, 0.96, 0.78, blast_alpha * 0.30),
                0.0,
            );
            const cw = @min(self.logical_w - margin * 2.0, self.ui.theme.px(600));
            const ch = self.ui.theme.px(188);
            const crash_card = Rect{
                .x = (self.logical_w - cw) * 0.5,
                .y = (self.logical_h - ch) * 0.5,
                .w = cw,
                .h = ch,
            };
            self.ui.panel(crash_card, self.ui.theme.px(16), false);
            const title = "SKIFF DESTROYED";
            self.ui.dl.textInRect(atlas, .{
                .x = crash_card.x + self.ui.theme.px(18),
                .y = crash_card.y + self.ui.theme.px(28),
                .w = crash_card.w - self.ui.theme.px(36),
                .h = self.ui.theme.px(52),
            }, self.ui.theme.px(30), title, self.ui.theme.danger, .center);
            self.ui.dl.textInRect(atlas, .{
                .x = crash_card.x + self.ui.theme.px(18),
                .y = crash_card.y + self.ui.theme.px(92),
                .w = crash_card.w - self.ui.theme.px(36),
                .h = self.ui.theme.px(28),
            }, self.ui.theme.px(13), "HARD IMPACT • VESSEL LOST • HULL DAMAGE 100%", self.ui.theme.text, .center);
            var countdown_buf: [96]u8 = undefined;
            const countdown_s = std.fmt.bufPrint(
                &countdown_buf,
                "AUTO-RESPAWN IN {d}s  •  SPACE TO RETRY NOW",
                .{@as(u32, @intFromFloat(@ceil(@max(self.crash_timer, 0.0))))},
            ) catch "AUTO-RESPAWNING • SPACE TO RETRY NOW";
            self.ui.dl.textInRect(atlas, .{
                .x = crash_card.x + self.ui.theme.px(18),
                .y = crash_card.y + self.ui.theme.px(132),
                .w = crash_card.w - self.ui.theme.px(36),
                .h = self.ui.theme.px(24),
            }, self.ui.theme.px(11.5), countdown_s, self.ui.theme.text_muted, .center);
        }

        if (self.train_death_active) {
            const elapsed = @max(0.0, self.train_death_duration - self.train_death_timer);
            const flash_alpha = (1.0 - m.smoothstep(0.0, 0.55, elapsed)) * 0.58;
            const screen_r = Rect{ .x = 0.0, .y = 0.0, .w = self.logical_w, .h = self.logical_h };
            // Full-screen crimson impact tint + initial hit flash
            self.ui.dl.roundedRect(
                screen_r,
                m.Vec4.init(0.32 + flash_alpha * 0.65, 0.02, 0.02, 0.42 + flash_alpha),
                0.0,
                m.Vec4{},
                0.0,
                0.0,
            );
            const dw = @min(self.logical_w - margin * 2.0, self.ui.theme.px(560));
            const dh = self.ui.theme.px(204);
            const death_card = Rect{
                .x = (self.logical_w - dw) * 0.5,
                .y = (self.logical_h - dh) * 0.5,
                .w = dw,
                .h = dh,
            };
            self.ui.panel(death_card, self.ui.theme.px(16), false);
            self.ui.dl.textInRect(atlas, .{
                .x = death_card.x + self.ui.theme.px(18),
                .y = death_card.y + self.ui.theme.px(24),
                .w = death_card.w - self.ui.theme.px(36),
                .h = self.ui.theme.px(48),
            }, self.ui.theme.px(28), "KILLED BY MAGLEV TRAIN", self.ui.theme.danger, .center);

            const line_label: []const u8 = switch (self.train_death_line) {
                .ew => "LINE A EXPRESS",
                .ns => "LINE B LOOP",
                .none => "QTP MAGLEV",
            };
            var detail_buf: [96]u8 = undefined;
            const detail_s = std.fmt.bufPrint(
                &detail_buf,
                "{s}  •  IMPACT {d:.0} m/s  •  FATAL COLLISION",
                .{ line_label, self.train_death_speed },
            ) catch "FATAL MAGLEV IMPACT";
            self.ui.dl.textInRect(atlas, .{
                .x = death_card.x + self.ui.theme.px(18),
                .y = death_card.y + self.ui.theme.px(82),
                .w = death_card.w - self.ui.theme.px(36),
                .h = self.ui.theme.px(26),
            }, self.ui.theme.px(13), detail_s, self.ui.theme.text, .center);

            // Smooth 5-second countdown progress bar
            const bar_w = death_card.w - self.ui.theme.px(72);
            const bar_h = self.ui.theme.px(8);
            const bar_x = death_card.x + self.ui.theme.px(36);
            const bar_y = death_card.y + self.ui.theme.px(120);
            const bar_frac = m.clamp(self.train_death_timer / @max(self.train_death_duration, 0.01), 0.0, 1.0);
            self.ui.dl.roundedRect(
                .{ .x = bar_x, .y = bar_y, .w = bar_w, .h = bar_h },
                m.Vec4.init(0.18, 0.08, 0.08, 0.85),
                bar_h * 0.5,
                m.Vec4{},
                0.0,
                0.0,
            );
            if (bar_frac > 0.005) {
                self.ui.dl.roundedRect(
                    .{ .x = bar_x, .y = bar_y, .w = bar_w * bar_frac, .h = bar_h },
                    self.ui.theme.danger,
                    bar_h * 0.5,
                    m.Vec4{},
                    0.0,
                    0.0,
                );
            }

            const secs_left: u32 = @max(@as(u32, 1), @as(u32, @intFromFloat(@ceil(@max(self.train_death_timer, 0.0)))));
            var cd_buf: [96]u8 = undefined;
            const cd_s = std.fmt.bufPrint(
                &cd_buf,
                "RESETTING TO START POSITION IN {d}s",
                .{secs_left},
            ) catch "RESETTING TO START POSITION...";
            self.ui.dl.textInRect(atlas, .{
                .x = death_card.x + self.ui.theme.px(18),
                .y = death_card.y + self.ui.theme.px(144),
                .w = death_card.w - self.ui.theme.px(36),
                .h = self.ui.theme.px(32),
            }, self.ui.theme.px(15), cd_s, self.ui.theme.text, .center);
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

    fn projectWorldPoint(vp: m.Mat4, p: m.Vec3, logical_w: f32, logical_h: f32) ?m.Vec2 {
        const clip = vp.mulVec4(m.Vec4.fromVec3(p, 1.0));
        if (clip.w <= 0.05) return null;
        const ndc_x = clip.x / clip.w;
        const ndc_y = clip.y / clip.w;
        return m.Vec2.init(
            (ndc_x * 0.5 + 0.5) * logical_w,
            (0.5 - ndc_y * 0.5) * logical_h,
        );
    }

    fn drawPlacementOutline(self: *App, atlas: *const FontAtlas) void {
        const eq_idx = self.inventory.equippedIndex() orelse return;
        const it = &self.inventory.items.items[eq_idx];
        const t = &self.ui.theme;
        const target = self.place_target;
        const ok_col = m.Vec4.init(0.28, 0.96, 0.78, 0.94);
        const bad_col = m.Vec4.init(0.98, 0.34, 0.24, 0.94);
        const line_col = if (target.has_hit and target.in_range) ok_col else bad_col;

        if (target.has_hit) {
            const cam = self.renderCameraBasis();
            const aspect = self.logical_w / @max(self.logical_h, 1.0);
            const vp = cam.viewProj(aspect);
            const world_mat = m.Mat4.fromTRS(
                target.world_pos,
                target.world_rot,
                m.Vec3.init(it.scale, it.scale, it.scale),
            );
            const ext = it.effectiveHitbox();
            const off = it.hitbox_offset;

            // 8 local corners of the item's oriented hitbox
            const local_corners = [8]m.Vec3{
                m.Vec3.init(off.x - ext.x, off.y - ext.y, off.z - ext.z),
                m.Vec3.init(off.x + ext.x, off.y - ext.y, off.z - ext.z),
                m.Vec3.init(off.x + ext.x, off.y + ext.y, off.z - ext.z),
                m.Vec3.init(off.x - ext.x, off.y + ext.y, off.z - ext.z),
                m.Vec3.init(off.x - ext.x, off.y - ext.y, off.z + ext.z),
                m.Vec3.init(off.x + ext.x, off.y - ext.y, off.z + ext.z),
                m.Vec3.init(off.x + ext.x, off.y + ext.y, off.z + ext.z),
                m.Vec3.init(off.x - ext.x, off.y + ext.y, off.z + ext.z),
            };
            var scr: [8]?m.Vec2 = @splat(null);
            for (local_corners, 0..) |lc, ci| {
                scr[ci] = projectWorldPoint(vp, world_mat.transformPoint(lc), self.logical_w, self.logical_h);
            }

            const edges = [12][2]usize{
                .{ 0, 1 }, .{ 1, 2 }, .{ 2, 3 }, .{ 3, 0 }, // front (-Z) face
                .{ 4, 5 }, .{ 5, 6 }, .{ 6, 7 }, .{ 7, 4 }, // back (+Z) face
                .{ 0, 4 }, .{ 1, 5 }, .{ 2, 6 }, .{ 3, 7 }, // connecting edges
            };
            const shadow_col = m.Vec4.init(0.02, 0.04, 0.06, 0.65);
            for (edges, 0..) |e, ei| {
                const a = scr[e[0]] orelse continue;
                const b = scr[e[1]] orelse continue;
                const thick = t.px(if (ei < 4) 2.4 else 1.8);
                self.ui.dl.line(a.x, a.y, b.x, b.y, thick + t.px(1.8), shadow_col);
                self.ui.dl.line(a.x, a.y, b.x, b.y, thick, line_col);
            }

            // Forward direction chevron on the -Z (beam/front) face so rotation is immediately clear
            const front_base = world_mat.transformPoint(m.Vec3.init(off.x, off.y, off.z - ext.z));
            const front_tip = world_mat.transformPoint(m.Vec3.init(off.x, off.y, off.z - ext.z - 0.065));
            const front_l = world_mat.transformPoint(m.Vec3.init(off.x - ext.x * 0.45, off.y, off.z - ext.z - 0.020));
            const front_r = world_mat.transformPoint(m.Vec3.init(off.x + ext.x * 0.45, off.y, off.z - ext.z - 0.020));
            if (projectWorldPoint(vp, front_base, self.logical_w, self.logical_h)) |pb| {
                if (projectWorldPoint(vp, front_tip, self.logical_w, self.logical_h)) |pt| {
                    self.ui.dl.line(pb.x, pb.y, pt.x, pt.y, t.px(2.4), line_col);
                    if (projectWorldPoint(vp, front_l, self.logical_w, self.logical_h)) |pl| {
                        self.ui.dl.line(pt.x, pt.y, pl.x, pl.y, t.px(2.0), line_col);
                    }
                    if (projectWorldPoint(vp, front_r, self.logical_w, self.logical_h)) |pr| {
                        self.ui.dl.line(pt.x, pt.y, pr.x, pr.y, t.px(2.0), line_col);
                    }
                }
            }

            // Surface intersection dot
            if (projectWorldPoint(vp, target.hit_pos, self.logical_w, self.logical_h)) |hp| {
                self.ui.dl.circle(hp.x, hp.y, t.px(4.5), line_col.withAlpha(0.35), line_col, 1.5);
            }
        }

        // Compact bottom-center placement status banner
        const margin = t.px(14);
        const bw = @min(t.px(560), self.logical_w - margin * 2.0);
        const bh = t.px(50);
        const bar_clearance = if (self.show_hud_bar) t.px(56) else t.px(8);
        const pill = Rect{
            .x = (self.logical_w - bw) * 0.5,
            .y = self.logical_h - margin - bar_clearance - bh,
            .w = bw,
            .h = bh,
        };
        self.ui.dl.roundedRect(pill, t.surface_hud.withAlpha(0.94), t.px(10), line_col.withAlpha(0.80), 1.4, 12.0);

        var top_buf: [144]u8 = undefined;
        const top_s = if (!target.has_hit)
            (std.fmt.bufPrint(&top_buf, "PLACE: {s}  •  AIM AT A SURFACE", .{it.name}) catch "PLACE MODE")
        else if (!target.in_range)
            (std.fmt.bufPrint(&top_buf, "TOO FAR ({d:.1}m / MAX {d:.1}m)  •  MOVE CLOSER TO PLACE", .{ target.distance, inventory_mod.MAX_PLACE_DISTANCE }) catch "TOO FAR")
        else
            (std.fmt.bufPrint(&top_buf, "PLACE: {s} ({d:.1}m)  •  ROT {d:.0}°  TILT {d:.0}°", .{ it.name, target.distance, self.place_yaw_deg, self.place_tilt_deg }) catch "PLACE MODE");
        self.ui.dl.textInRect(atlas, .{ .x = pill.x + t.px(10), .y = pill.y + t.px(6), .w = pill.w - t.px(20), .h = t.px(18) }, t.px(11.4), top_s, line_col, .center);
        self.ui.dl.textInRect(
            atlas,
            .{ .x = pill.x + t.px(10), .y = pill.y + t.px(26), .w = pill.w - t.px(20), .h = t.px(18) },
            t.px(10.0),
            "Scroll: Rotate  •  Shift+Scroll: Tilt 90°  •  P / Space / Click: Confirm  •  Esc: Cancel",
            t.text_muted,
            .center,
        );
    }

    fn drawWorldItemMarkers(self: *App, atlas: *const FontAtlas) void {
        const cam = self.renderCameraBasis();
        const p = self.probeCoords();
        const hovered = self.inventory.pickHoveredWorldItem(
            cam,
            self.logical_w,
            self.logical_h,
            self.ui.theme.scale,
            p.x,
            p.y,
        );
        self.hovered_item = if (hovered) |hi|
            (if (self.shouldPreferWorldItem(hi, self.hovered_control_idx)) hi else null)
        else
            null;

        const aspect = self.logical_w / @max(self.logical_h, 1.0);
        const vp = cam.viewProj(aspect);
        const t = &self.ui.theme;
        const pulse = 0.5 + 0.5 * @sin(self.ui_time * 3.6);

        for (self.inventory.items.items, 0..) |*it, idx| {
            if (it.location != .world or !it.visible_world) continue;
            const center = it.worldCenter();
            const delta = center.sub(cam.pos);
            const dist = delta.len();
            if (dist < 0.14 or dist > 6.0) continue;
            if (delta.dot(cam.fwd) <= 0.08) continue;

            const clip = vp.mulVec4(m.Vec4.fromVec3(center, 1.0));
            if (clip.w <= 0.12) continue;
            const ndc_x = clip.x / clip.w;
            const ndc_y = clip.y / clip.w;
            if (@abs(ndc_x) > 1.08 or @abs(ndc_y) > 1.08) continue;
            const ax = (ndc_x * 0.5 + 0.5) * self.logical_w;
            const ay = (0.5 - ndc_y * 0.5) * self.logical_h;

            const is_hot = self.hovered_item != null and self.hovered_item.?.item_idx == idx;
            const accent = it.rarity.color();
            const alpha = m.clamp(m.smoothstep(6.0, 4.2, dist), 0.0, 1.0);
            if (alpha < 0.04) continue;

            if (!is_hot) {
                const ring_r = t.px(8.5 + 1.8 * pulse);
                const dot_r = t.px(3.2);
                self.ui.dl.circle(ax, ay, ring_r, m.Vec4.init(0.06, 0.08, 0.11, 0.55 * alpha), accent.withAlpha(0.85 * alpha), 1.5);
                self.ui.dl.circle(ax, ay, dot_r, accent.withAlpha(0.95 * alpha), m.Vec4{}, 0.0);
                continue;
            }

            const cw = t.px(292);
            const ch = t.px(60);
            const pad_x = t.px(18);
            const pad_top = t.px(56);
            const pad_bot = t.px(68);
            const rx = m.clamp(ax - cw * 0.5, pad_x, @max(self.logical_w - pad_x - cw, pad_x));
            const ry = m.clamp(ay - ch - t.px(14), pad_top, @max(self.logical_h - pad_bot - ch, pad_top));
            const card = Rect{ .x = rx, .y = ry, .w = cw, .h = ch };

            self.ui.dl.roundedRect(card, t.surface_hud.withAlpha(0.95), t.px(10), accent.withAlpha(0.85), 1.5, 14.0);
            var title_buf: [128]u8 = undefined;
            const title = std.fmt.bufPrint(&title_buf, "{s}  •  {s}", .{ it.rarity.badge(), it.name }) catch it.name;
            self.ui.dl.text(atlas, card.x + t.px(12), card.y + t.px(10), t.px(11.8), title, accent);

            var sub_buf: [128]u8 = undefined;
            const sub = if (it.has_power) blk: {
                const pct: u32 = @intFromFloat(@round(m.clamp(it.battery, 0.0, 1.0) * 100.0));
                break :blk std.fmt.bufPrint(
                    &sub_buf,
                    "{s}  •  BAT {d}%{s}",
                    .{
                        if (it.carryable) "[Space / Click] Pick Up" else "Custom World Object",
                        pct,
                        if (!it.rechargeable) " (No-Chg)" else "",
                    },
                ) catch "[Space / Click] Pick Up";
            } else blk: {
                break :blk if (it.carryable) "[Space / Click] Pick Up" else "Custom World Object";
            };
            self.ui.dl.text(atlas, card.x + t.px(12), card.y + t.px(33), t.px(10.8), sub, t.text);
        }
    }

    fn drawEquippedItemHud(self: *App, atlas: *const FontAtlas, margin: f32) void {
        const eq_idx = self.inventory.equippedIndex() orelse return;
        const it = &self.inventory.items.items[eq_idx];
        const t = &self.ui.theme;
        const accent = it.rarity.color();

        const cw = t.px(268);
        const ch = if (it.has_power) t.px(66) else t.px(48);
        const bar_clearance = if (self.show_hud_bar) t.px(52) else t.px(6);
        const card = Rect{
            .x = self.logical_w - margin - cw,
            .y = self.logical_h - margin - bar_clearance - ch,
            .w = cw,
            .h = ch,
        };
        self.ui.dl.roundedRect(card, t.surface_hud.withAlpha(0.92), t.px(10), accent.withAlpha(0.55), 1.2, 10.0);

        const dot_x = card.x + t.px(13);
        const dot_y = card.y + t.px(15);
        self.ui.dl.circle(dot_x, dot_y, t.px(4.2), accent, m.Vec4{}, 0.0);

        var name_buf: [96]u8 = undefined;
        const name_line = std.fmt.bufPrint(&name_buf, "{s}", .{it.name}) catch it.name;
        self.ui.dl.text(atlas, card.x + t.px(24), card.y + t.px(8), t.px(11.2), name_line, t.text);

        if (it.has_power) {
            const pct: u32 = @intFromFloat(@round(m.clamp(it.battery, 0.0, 1.0) * 100.0));
            const status_txt = if (it.battery <= 0.0001)
                "DEAD"
            else if (it.powered_on)
                "ON"
            else
                "OFF";
            const status_col = if (it.battery <= 0.0001)
                t.danger
            else if (it.powered_on)
                m.Vec4.init(0.32, 0.94, 0.56, 1.0)
            else
                t.text_muted;
            var stat_buf: [32]u8 = undefined;
            const stat_s = std.fmt.bufPrint(&stat_buf, "{s} {d}%", .{ status_txt, pct }) catch status_txt;
            const sw = atlas.measureWidth(stat_s, t.px(10.5));
            self.ui.dl.text(atlas, card.x + card.w - t.px(12) - sw, card.y + t.px(8), t.px(10.5), stat_s, status_col);

            const track = Rect{
                .x = card.x + t.px(12),
                .y = card.y + t.px(29),
                .w = card.w - t.px(24),
                .h = t.px(6),
            };
            self.ui.dl.roundedRect(track, m.Vec4.init(0.0, 0.0, 0.0, 0.48), t.px(3), m.Vec4{}, 0, 0);
            const fill_w = track.w * m.clamp(it.battery, 0.0, 1.0);
            if (fill_w > 1.0) {
                const bar_col = if (it.battery < 0.14)
                    t.danger
                else if (it.battery < 0.35)
                    m.Vec4.init(0.96, 0.72, 0.24, 1.0)
                else
                    accent;
                self.ui.dl.roundedRect(.{ .x = track.x, .y = track.y, .w = fill_w, .h = track.h }, bar_col, t.px(3), m.Vec4{}, 0, 0);
            }
            const hint = if (!it.rechargeable)
                "U Power • P Place • B Drop • No-Chg"
            else
                "U Power • P Place • B Drop • I Pack";
            self.ui.dl.text(atlas, card.x + t.px(12), card.y + t.px(43), t.px(9.6), hint, t.text_muted);
        } else {
            self.ui.dl.text(atlas, card.x + t.px(12), card.y + t.px(27), t.px(9.8), "P Place • B Drop • I Pack", t.text_muted);
        }
    }

    fn drawInventoryOverlay(self: *App, atlas: *const FontAtlas, margin: f32) void {
        const t = &self.ui.theme;
        const pw = @min(t.px(470), self.logical_w - margin * 2.0);
        const ph = @min(t.px(560), self.logical_h - margin * 2.0 - t.px(56));
        const panel_r = Rect{
            .x = (self.logical_w - pw) * 0.5,
            .y = (self.logical_h - ph) * 0.5 - t.px(14),
            .w = pw,
            .h = ph,
        };
        self.ui.panel(panel_r, t.px(14), false);

        const x = panel_r.x + t.px(18);
        const w = panel_r.w - t.px(36);
        var y = panel_r.y + t.px(16);

        var hdr_buf: [64]u8 = undefined;
        const hdr = std.fmt.bufPrint(&hdr_buf, "INVENTORY PACK  ({d} CARRIED)", .{self.inventory.carriedCount()}) catch "INVENTORY PACK";
        self.ui.dl.text(atlas, x, y + t.px(4), t.px(13.0), hdr, t.accent);

        const close_w = t.px(74);
        if (self.ui.button(atlas, "inv_close", .{ .x = x + w - close_w, .y = y, .w = close_w, .h = t.px(26) }, "Close (I)", false)) {
            self.setInventoryOpen(false);
            return;
        }
        const rel_w = t.px(74);
        if (self.ui.button(atlas, "inv_reload", .{ .x = x + w - close_w - t.px(6) - rel_w, .y = y, .w = rel_w, .h = t.px(26) }, "Sync", false)) {
            _ = self.inventory.loadFromDisk(self.io) catch false;
            self.syncInventoryMesh();
            self.showToast("Reloaded per-save inventory & custom 3D models");
        }
        y += t.px(38);

        var action_equip: ?usize = null;
        var action_unequip = false;
        var action_toggle: ?usize = null;
        var action_drop: ?usize = null;

        const eq_idx = self.inventory.equippedIndex();
        var shown_carried: usize = 0;
        var world_total: usize = 0;

        for (self.inventory.items.items, 0..) |*it, idx| {
            if (it.location != .inventory) {
                world_total += 1;
                continue;
            }
            shown_carried += 1;
            const card_h = if (it.has_power) t.px(116) else t.px(94);
            if (y + card_h > panel_r.y + panel_r.h - t.px(46)) break;

            const is_eq = (eq_idx != null and eq_idx.? == idx);
            const accent = it.rarity.color();
            const cr = Rect{ .x = x, .y = y, .w = w, .h = card_h };
            self.ui.dl.roundedRect(
                cr,
                m.Vec4.init(0.08, 0.10, 0.14, 0.90),
                t.px(10),
                if (is_eq) accent.withAlpha(0.85) else t.border.withAlpha(0.25),
                if (is_eq) 1.5 else 1.0,
                0.0,
            );

            var title_buf: [144]u8 = undefined;
            const title = if (is_eq)
                (std.fmt.bufPrint(&title_buf, "{s}  •  {s}  [EQUIPPED]", .{ it.rarity.badge(), it.name }) catch it.name)
            else
                (std.fmt.bufPrint(&title_buf, "{s}  •  {s}", .{ it.rarity.badge(), it.name }) catch it.name);
            self.ui.dl.text(atlas, cr.x + t.px(12), cr.y + t.px(10), t.px(11.6), title, accent);

            if (it.description.len > 0) {
                const desc_slice = if (it.description.len > 64) it.description[0..64] else it.description;
                self.ui.dl.text(atlas, cr.x + t.px(12), cr.y + t.px(29), t.px(10.0), desc_slice, t.text_muted);
            }

            var meta_buf: [128]u8 = undefined;
            const meta = std.fmt.bufPrint(&meta_buf, "Model: {s}  •  {d:.2} kg", .{
                if (it.model.len > 0) it.model else "(procedural)",
                it.mass_kg,
            }) catch it.model;
            self.ui.dl.text(atlas, cr.x + t.px(12), cr.y + t.px(45), t.px(9.6), meta, t.text_muted);

            var btn_y = cr.y + t.px(62);
            if (it.has_power) {
                const pct: u32 = @intFromFloat(@round(m.clamp(it.battery, 0.0, 1.0) * 100.0));
                var bat_buf: [64]u8 = undefined;
                const bat_s = std.fmt.bufPrint(&bat_buf, "BAT {d}%  •  {s}{s}", .{
                    pct,
                    if (it.battery <= 0.0001) "DEPLETED" else if (it.powered_on) "POWER ON" else "POWER OFF",
                    if (!it.rechargeable) "  •  NON-RECHARGEABLE" else "",
                }) catch "BAT";
                const bat_col = if (it.battery < 0.14) t.danger else if (it.powered_on) m.Vec4.init(0.32, 0.94, 0.56, 1.0) else t.text;
                self.ui.dl.text(atlas, cr.x + t.px(12), cr.y + t.px(61), t.px(9.8), bat_s, bat_col);

                const track = Rect{ .x = cr.x + t.px(12), .y = cr.y + t.px(75), .w = cr.w - t.px(24), .h = t.px(5) };
                self.ui.dl.roundedRect(track, m.Vec4.init(0.0, 0.0, 0.0, 0.5), t.px(2.5), m.Vec4{}, 0, 0);
                const fw = track.w * m.clamp(it.battery, 0.0, 1.0);
                if (fw > 1.0) {
                    self.ui.dl.roundedRect(.{ .x = track.x, .y = track.y, .w = fw, .h = track.h }, if (it.battery < 0.14) t.danger else accent, t.px(2.5), m.Vec4{}, 0, 0);
                }
                btn_y = cr.y + t.px(84);
            }

            var bx = cr.x + t.px(12);
            const bh = t.px(24);
            if (it.equippable) {
                var bid_buf: [24]u8 = undefined;
                const bid = std.fmt.bufPrint(&bid_buf, "inv_eq_{d}", .{idx}) catch "inv_eq";
                const bw = t.px(92);
                if (self.ui.button(atlas, bid, .{ .x = bx, .y = btn_y, .w = bw, .h = bh }, if (is_eq) "Unequip" else "Equip", is_eq)) {
                    if (is_eq) action_unequip = true else action_equip = idx;
                }
                bx += bw + t.px(8);
            }
            if (it.has_power) {
                var pid_buf: [24]u8 = undefined;
                const pid = std.fmt.bufPrint(&pid_buf, "inv_pw_{d}", .{idx}) catch "inv_pw";
                const bw = t.px(96);
                const plbl = if (it.battery <= 0.0001) "Dead (0%)" else if (it.powered_on) "Turn Off (U)" else "Turn On (U)";
                if (self.ui.button(atlas, pid, .{ .x = bx, .y = btn_y, .w = bw, .h = bh }, plbl, it.powered_on)) {
                    action_toggle = idx;
                }
                bx += bw + t.px(8);
            }
            {
                var did_buf: [24]u8 = undefined;
                const did = std.fmt.bufPrint(&did_buf, "inv_dr_{d}", .{idx}) catch "inv_dr";
                const bw = t.px(92);
                if (self.ui.button(atlas, did, .{ .x = bx, .y = btn_y, .w = bw, .h = bh }, "Drop Here (B)", false)) {
                    action_drop = idx;
                }
            }

            y += card_h + t.px(10);
        }

        if (shown_carried == 0) {
            self.ui.dl.text(
                atlas,
                x,
                y + t.px(12),
                t.px(11.5),
                "Pack is empty. Look at a fabricated 3D object and press Space or Click to pick it up.",
                t.text_muted,
            );
        }

        // Footer: save inventory summary
        const foot_y = panel_r.y + panel_r.h - t.px(30);
        var foot_buf: [160]u8 = undefined;
        const foot = std.fmt.bufPrint(&foot_buf, "World objects in save: {d}  •  Custom models load from save folder (auto-synced)", .{world_total}) catch "Custom objects auto-synced from save folder";
        self.ui.dl.text(atlas, x, foot_y, t.px(9.8), foot, t.text_muted);

        if (action_unequip) {
            self.inventory.unequip();
            self.persistInventory();
            audio.beep(480.0, 30, 1);
            self.showToast("Unequipped item");
        } else if (action_equip) |ei| {
            if (self.inventory.equipItem(ei)) {
                self.persistInventory();
                audio.beep(720.0, 40, 1);
                self.showToastFmt("Equipped {s} — Press U or Right-Click to use", .{self.inventory.items.items[ei].name});
            }
        }
        if (action_toggle) |ti| {
            self.toggleInventoryItemPower(ti);
        }
        if (action_drop) |di| {
            self.dropInventoryItem(di);
            self.setInventoryOpen(false);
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

        const want_hover: f32 = if (self.hovered_control_idx != null or self.hovered_item != null or self.ui.hot_id != 0) 1.0 else 0.0;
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

test "fast skiff motion is swept against the ground instead of tunneling through it" {
    var app: App = undefined;
    app.camera = Camera{};
    app.camera.seated_ctrl.has_bounds = true;
    app.camera.seated_ctrl.bounds_min_x = -2.0;
    app.camera.seated_ctrl.bounds_max_x = 2.0;
    app.camera.seated_ctrl.bounds_min_z = -2.0;
    app.camera.seated_ctrl.bounds_max_z = 2.0;

    const hit = app.sweepSkiffGround(m.Vec3.init(0.0, 24.0, 0.0), m.Vec3.init(0.0, -18.0, 0.0)) orelse
        return error.TestUnexpectedResult;
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), hit.floor_y, 1e-4);
    try std.testing.expectApproxEqAbs(@as(f32, 1.305), hit.pos.y, 0.02);
}

test "train hit kills player immediately, counts down 5 seconds, and resets to workspace start position" {
    var app: App = undefined;
    app.gpa = std.testing.allocator;
    app.scene = null;
    app.current_path = null;
    app.camera = Camera{};
    app.subway = .{};
    app.subway_dyn_count = 0;
    app.links = addon_mod.LinkSet.init(std.testing.allocator);
    defer app.links.deinit();
    app.tiles = tiles_mod.TileStreamer.init(std.testing.allocator);
    app.state = @import("scene/state.zig").StateStore.init(std.testing.allocator);
    defer app.state.deinit();
    app.crash_active = false;
    app.transition = null;
    app.train_death_active = false;
    app.train_death_timer = 0.0;
    app.train_death_duration = App.TRAIN_DEATH_COUNTDOWN_SEC;
    app.train_death_speed = 0.0;
    app.train_death_line = .none;
    app.train_death_last_sec = 5;
    app.rest_pose = null;
    app.active_computer_idx = null;
    app.inventory_open = false;
    app.place_mode = false;
    app.place_anim = .{};
    app.press_place_click = false;
    app.toast_msg = null;
    defer if (app.toast_msg) |msg| app.gpa.free(msg);
    app.toast_ttl = 0.0;
    app.key_w = true;
    app.key_a = false;
    app.key_s = false;
    app.key_d = false;
    app.key_q = false;
    app.key_e = false;
    app.key_up = false;
    app.key_down = false;
    app.key_left = false;
    app.key_right = false;
    app.key_shift = false;
    app.key_space = false;
    app.key_strafe_left = false;
    app.key_strafe_right = false;
    app.key_strafe_up = false;
    app.key_strafe_down = false;

    // Seed a workspace whose start position is Founder's Apron (0.0, 1.58, 19.5)
    var sc = model.Scene{
        .arena = std.heap.ArenaAllocator.init(std.testing.allocator),
        .name = "Quincy Hub Test",
        .camera = .{
            .mode = .walk,
            .seat_eye = m.Vec3.init(0.0, 1.58, 19.5),
            .yaw_deg = 180.0,
            .pitch_deg = -3.0,
            .has_bounds = true,
            .bounds_min_x = -26.5,
            .bounds_max_x = 26.5,
            .bounds_min_z = -26.5,
            .bounds_max_z = 26.5,
        },
    };
    defer sc.arena.deinit();
    app.scene = sc;
    app.camera.setFromSpec(sc.camera, true);

    // Move player deep into the underground EW tunnel at x = 90.0, y = -8.0, z = -25.2
    app.camera.seated_ctrl.setFloorElevation(spaceport_mod.SUBWAY_FLOOR_Y);
    app.camera.seated_ctrl.scoot_offset.x = 90.0;
    app.camera.seated_ctrl.scoot_offset.z = spaceport_mod.EW_TRACK_Z - 19.5;
    app.camera.cur_pose = app.camera.seated_ctrl.currentPose();

    // Train hits player!
    app.beginTrainDeath(.ew, 52.0);
    try std.testing.expect(app.train_death_active);
    try std.testing.expectApproxEqAbs(@as(f32, 5.0), app.train_death_timer, 1e-4);
    try std.testing.expect(!app.key_w);

    // 4.5s later: still dead and counting down
    var elapsed: f32 = 0.0;
    while (elapsed < 4.5) : (elapsed += 0.1) {
        app.stepTrainDeath(0.1);
    }
    try std.testing.expect(app.train_death_active);
    try std.testing.expect(app.train_death_timer > 0.3 and app.train_death_timer < 0.7);

    // Cross the 5.0s mark: automatically resets to the first position in the current workspace!
    while (elapsed < 5.2) : (elapsed += 0.1) {
        app.stepTrainDeath(0.1);
    }
    try std.testing.expect(!app.train_death_active);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), app.camera.seated_ctrl.floor_y, 1e-4);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), app.camera.cur_pose.pos.x, 0.1);
    try std.testing.expectApproxEqAbs(@as(f32, 1.58), app.camera.cur_pose.pos.y, 0.1);
    try std.testing.expectApproxEqAbs(@as(f32, 19.5), app.camera.cur_pose.pos.z, 0.1);
}

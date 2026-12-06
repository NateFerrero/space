const std = @import("std");
const Allocator = std.mem.Allocator;
const m = @import("../math.zig");
const cam_mod = @import("../camera.zig");
const expr = @import("expr.zig");
const kf = @import("keyframes.zig");

pub const ScalarVal = union(enum) {
    constant: f32,
    expr: expr.Expr,
    track: kf.ScalarTrack,

    pub fn eval(self: ScalarVal, t: f32, vars: []const expr.Expr.VarEntry) f32 {
        return switch (self) {
            .constant => |v| v,
            .expr => |*e| e.evalScalar(t, vars),
            .track => |tr| tr.eval(t),
        };
    }

    pub fn isDynamic(self: ScalarVal) bool {
        return self != .constant;
    }
};

pub const Vec3Val = union(enum) {
    constant: m.Vec3,
    expr: expr.Expr,
    track: kf.Vec3Track,

    pub fn eval(self: Vec3Val, t: f32, vars: []const expr.Expr.VarEntry) m.Vec3 {
        return switch (self) {
            .constant => |v| v,
            .expr => |*e| e.evalVec3(t, vars),
            .track => |tr| tr.eval(t),
        };
    }

    pub fn isDynamic(self: Vec3Val) bool {
        return self != .constant;
    }
};

pub const PatternKind = enum(u8) {
    solid = 0,
    wood = 1,
    brushed_metal = 2,
    hull_panel = 3,
    fabric = 4,
    rug = 5,
    grid = 6,
    checker = 7,
    hazard = 8,
    foliage = 9,
    facade_bazaar = 10,
    facade_hab = 11,
    facade_guild = 12,
    facade_industrial = 13,
    facade_warehouse = 14,
    facade_neon = 15,
    city_plaza = 16,
    facade_dome = 17,
    /// Marks a material as a planar mirror; the renderer samples the scene reflected across Scene.mirror.
    mirror = 18,
};

pub const Material = struct {
    name: []const u8,
    albedo: Vec3Val = .{ .constant = m.Vec3.init(0.75, 0.76, 0.78) },
    roughness: ScalarVal = .{ .constant = 0.45 },
    metallic: ScalarVal = .{ .constant = 0.0 },
    emission: Vec3Val = .{ .constant = m.Vec3.zero },
    pattern: PatternKind = .solid,
    pattern_scale: f32 = 1.0,
    pattern_strength: f32 = 0.18,
    sheen: f32 = 0.0,
    /// 0 = opaque, 1 = fully transmissive (glass / canopy). Uses fresnel + env refraction cue.
    transmission: f32 = 0.0,
    /// Index of refraction used for glass fresnel (air≈1, glass≈1.45–1.55).
    ior: f32 = 1.45,
    /// Extra glossy clearcoat layer (0..1) for lacquered / wet / polished surfaces.
    clearcoat: f32 = 0.0,
    clearcoat_roughness: f32 = 0.08,
};

pub const ScreenTheme = enum(u8) {
    amber = 0,
    green = 1,
    cyan = 2,
    paper = 3,
    bot = 4,
    nixie = 5,
    plaque = 6,
};

pub const ScreenMode = enum(u8) {
    terminal = 0,
    telemetry = 1,
    oscilloscope = 2,
    radar = 3,
    bot_face = 4,
    clock = 5,
    label = 6,
};

pub const ScreenStateSpec = struct {
    when: []const u8 = "",
    theme: ?ScreenTheme = null,
    title: ?[]const u8 = null,
    lines: ?[]const []const u8 = null,
};

pub const ScreenSpec = struct {
    size: m.Vec2 = m.Vec2.init(0.48, 0.30),
    theme: ScreenTheme = .amber,
    mode: ScreenMode = .terminal,
    title: []const u8 = "",
    lines: []const []const u8 = &.{},
    font_scale: f32 = 1.0,
    states: []const ScreenStateSpec = &.{},
};

pub const ContactShadow = struct {
    size: m.Vec2 = m.Vec2.init(0.25, 0.25), // half-extents (rx, rz)
    offset: m.Vec3 = m.Vec3.init(0.0, 0.002, 0.0),
    opacity: f32 = 0.42,
    corner_ratio: f32 = 0.35, // 0 = sharp rect, 1 = circle
};

pub const GlowSprite = struct {
    radius: f32 = 0.16,
    offset: m.Vec3 = m.Vec3.zero,
    color: Vec3Val = .{ .constant = m.Vec3.init(1.0, 0.76, 0.38) },
    intensity: ScalarVal = .{ .constant = 0.35 },
};

pub const Shape = union(enum) {
    none: void,
    box: struct {
        size: m.Vec3 = m.Vec3.init(0.25, 0.25, 0.25), // half-extents
        ao_bottom: f32 = 0.88,
    },
    bevel_box: struct {
        size: m.Vec3 = m.Vec3.init(0.25, 0.25, 0.25), // half-extents
        bevel: f32 = 0.015,
        ao_bottom: f32 = 0.88,
    },
    cylinder: struct {
        r_bottom: f32 = 0.15,
        r_top: f32 = 0.15,
        h: f32 = 0.30, // full height (centered at y = 0, spans -h/2 .. +h/2)
        sides: u16 = 14,
        cup_wall: f32 = 0.0, // > 0 generates an open-top hollow cup/mug/pot!
        ao_bottom: f32 = 0.86,
    },
    sphere: struct {
        radii: m.Vec3 = m.Vec3.init(0.20, 0.20, 0.20),
        rings: u16 = 8,
        sectors: u16 = 14,
    },
    wedge: struct {
        size: m.Vec3 = m.Vec3.init(0.25, 0.15, 0.25), // half-extents
        ao_bottom: f32 = 0.88,
    },
    torus: struct {
        major: f32 = 0.25,
        minor: f32 = 0.04,
        arc_deg: f32 = 360.0,
        sides: u16 = 18,
        tube_sides: u16 = 8,
    },
    tube: struct {
        points: []const m.Vec3 = &.{},
        r: f32 = 0.010,
        sides: u16 = 6,
    },
    nozzle_ring: struct {
        ring_r: f32 = 3.0,
        count: u16 = 24,
        r_bottom: f32 = 0.14,
        r_top: f32 = 0.22,
        h: f32 = 1.0,
        cup_wall: f32 = 0.04,
        cant_deg: f32 = -14.0,
        sides: u16 = 8,
        ao_bottom: f32 = 0.72,
    },
};

pub const RepeatSpec = struct {
    count: u32 = 1,
    step: m.Vec3 = m.Vec3.zero,
    rot_step: m.Vec3 = m.Vec3.zero,
};

pub const SceneNode = struct {
    name: []const u8 = "",
    role: []const u8 = "",
    shape: Shape = .none,
    use_prefab: ?[]const u8 = null,
    material: ?u32 = null,

    pos: Vec3Val = .{ .constant = m.Vec3.zero },
    rot: Vec3Val = .{ .constant = m.Vec3.zero },
    scale: Vec3Val = .{ .constant = m.Vec3.one },

    repeat: ?RepeatSpec = null,
    screen: ?ScreenSpec = null,
    contact_shadow: ?ContactShadow = null,
    glow: ?GlowSprite = null,
    children: []const SceneNode = &.{},
};

pub const PrefabDef = struct {
    name: []const u8,
    node: SceneNode,
};

pub const PointLight = struct {
    name: []const u8 = "light",
    pos: Vec3Val = .{ .constant = m.Vec3.init(0, 2.0, 0) },
    color: Vec3Val = .{ .constant = m.Vec3.init(1.0, 0.85, 0.65) },
    intensity: ScalarVal = .{ .constant = 1.5 },
    radius: f32 = 4.5,
};

pub const Environment = struct {
    sky_top: m.Vec3 = m.Vec3.init(0.012, 0.018, 0.036),
    sky_horizon: m.Vec3 = m.Vec3.init(0.045, 0.085, 0.145),
    sky_bottom: m.Vec3 = m.Vec3.init(0.010, 0.012, 0.022),
    nebula_color: m.Vec3 = m.Vec3.init(0.14, 0.34, 0.42),
    nebula_accent: m.Vec3 = m.Vec3.init(0.62, 0.28, 0.16),
    planet_dir: m.Vec3 = m.Vec3.init(-0.35, 0.22, -0.91),
    planet_color: m.Vec3 = m.Vec3.init(0.76, 0.56, 0.38),
    planet_radius: f32 = 0.16,
    /// Optional world-space planet center. When non-zero, the planet is rendered as a real distant body
    /// with camera parallax instead of a view-direction backdrop.
    planet_center: m.Vec3 = m.Vec3.zero,
    /// World-space planet radius (metres) used when planet_center is set.
    planet_radius_world: f32 = 0.0,
    star_density: f32 = 1.0,

    sun_dir: Vec3Val = .{ .constant = m.Vec3.init(-0.42, 0.48, -0.77) },
    sun_color: m.Vec3 = m.Vec3.init(0.82, 0.90, 1.0),
    sun_intensity: ScalarVal = .{ .constant = 0.85 },

    hemi_sky: m.Vec3 = m.Vec3.init(0.16, 0.20, 0.28),
    hemi_ground: m.Vec3 = m.Vec3.init(0.22, 0.16, 0.11),
    ambient: ScalarVal = .{ .constant = 0.42 },

    fog_color: m.Vec3 = m.Vec3.init(0.05, 0.06, 0.09),
    fog_density: f32 = 0.008,
};

pub const VarDef = struct {
    name: []const u8,
    val: ScalarVal,
};

/// A small runtime integrator: while `active_when` holds, `name` climbs by `rate` per second;
/// otherwise it falls by `decay` per second. The value is clamped to `min..max`, which makes it
/// useful for things like a filling basin where an overflow drain must cap the level.
pub const SimVar = struct {
    name: []const u8 = "",
    active_when: []const u8 = "",
    rate: f32 = 0.0,
    decay: f32 = 0.0,
    min: f32 = 0.0,
    max: f32 = 1.0,
    initial: f32 = 0.0,
};

pub const GlanceDef = struct {
    name: []const u8,
    yaw_deg: f32,
    pitch_deg: f32,
    lean: f32 = 0.0,
};

pub const SpawnDef = struct {
    name: []const u8,
    camera: cam_mod.CameraSpec = .{},
    has_entry_pose: bool = false,
    entry_pos: m.Vec3 = m.Vec3.zero,
    entry_yaw_deg: f32 = 0.0,
    entry_pitch_deg: f32 = 0.0,
};

pub const ControlKind = enum(u8) {
    portal = 0,
    computer = 1,
    action = 2,
    /// Summons an add-on link (see `AddonLink`): loads a standalone scene and stitches it
    /// into the active scene once it "arrives" — no scene transition / cutscene.
    summon = 3,
};

pub const ControlDef = struct {
    name: []const u8 = "door_control",
    /// Which stitched scene this control belongs to. Empty = the host scene.
    /// Only controls in the player's current scope are shown or triggered.
    scope: []const u8 = "",
    kind: ControlKind = .portal,
    label: []const u8 = "Door",
    prompt: []const u8 = "Enter",
    instructions: []const u8 = "",
    pos: m.Vec3 = m.Vec3.init(0, 1.35, 0),
    card_offset: m.Vec2 = .{},
    normal: m.Vec3 = m.Vec3.zero,
    max_distance: f32 = 6.5,

    requires: []const u8 = "",
    locked_label: []const u8 = "",
    locked_prompt: []const u8 = "",
    locked_hint: []const u8 = "",
    locked_computer: []const u8 = "",

    target_scene: []const u8 = "",
    target_spawn: []const u8 = "",
    target_computer: []const u8 = "",
    /// Name of the `AddonLink` this control summons (`kind == .summon`).
    addon: []const u8 = "",

    set_var: []const u8 = "",
    set_value: f32 = 1.0,
    /// Stateful controls toggle this var. For summon pads, the parser infers it from the linked
    /// add-on's `closed_var`, allowing the pad to close/reopen the doorway once the link is ready.
    toggle_var: []const u8 = "",
    /// Session-only state: the var this control sets/toggles is runtime state (never saved; reset when the
    /// scene changes) — e.g. a door that is closed/locked from inside.
    runtime: bool = false,
    default_value: ?f32 = null,
    off_label: []const u8 = "",
    /// Label of a stateful toggle while it is ON (default: `<label> • ON`).
    on_label: []const u8 = "",
    off_prompt: []const u8 = "",
    hint: []const u8 = "",
    done_label: []const u8 = "",
    done_prompt: []const u8 = "",
    /// Badge text on the floating card once a `.summon` control's link is ready (default "DONE").
    done_badge: []const u8 = "",
    toast: []const u8 = "",
    toast_on: []const u8 = "",
    toast_off: []const u8 = "",

    has_cutscene_cam: bool = false,
    cutscene_cam_pos: m.Vec3 = m.Vec3.zero,
    cutscene_cam_target: m.Vec3 = m.Vec3.zero,
    cutscene_fov_deg: f32 = 46.0,
    cutscene_title: []const u8 = "",
    cutscene_subtitle: []const u8 = "",
};

pub const ComputerAction = struct {
    label: []const u8 = "Execute",
    desc: []const u8 = "",
    requires: []const u8 = "",
    blocked_msg: []const u8 = "",
    look_at_control: []const u8 = "",
    set_var: []const u8 = "",
    set_value: f32 = 1.0,
    toggle_var: []const u8 = "",
    done_label: []const u8 = "",
    toast: []const u8 = "",
    close_on_exec: bool = false,
};

pub const ComputerDef = struct {
    name: []const u8 = "terminal",
    title: []const u8 = "SYSTEM TERMINAL",
    subtitle: []const u8 = "",
    theme: ScreenTheme = .cyan,
    usage_guide: []const u8 = "",
    lines: []const []const u8 = &.{},
    states: []const ScreenStateSpec = &.{},
    actions: []const ComputerAction = &.{},
};

pub const ProtocolStep = struct {
    title: []const u8 = "",
    instruction: []const u8 = "",
    done_when: []const u8 = "",
    target_control: []const u8 = "",
};

pub const ProtocolSpec = struct {
    title: []const u8 = "",
    summary: []const u8 = "",
    done_summary: []const u8 = "",
    done_target_control: []const u8 = "",
    steps: []const ProtocolStep = &.{},
};

/// Axis-aligned walkable floor rectangle (XZ plane, with optional floor height or ramp slope).
pub const WalkRect = struct {
    min_x: f32,
    max_x: f32,
    min_z: f32,
    max_z: f32,
    /// Floor elevation (metres, default 0.0). When `ramp_axis != 0`, `y0` is elevation at `min` and `y1` at `max`.
    y0: f32 = 0.0,
    y1: f32 = 0.0,
    /// 0 = flat at `y0`, 1 = linear ramp along X (`min_x -> max_x`), 2 = linear ramp along Z (`min_z -> max_z`).
    ramp_axis: u8 = 0,
};

/// An "add-on link": a standalone `.dfs` scene (e.g. an elevator car or a deck lobby) that is
/// summoned on demand and *stitched* into the scene that declares the link, instead of being
/// entered through a door + scene transition.
///
/// The linked scene is mounted at `pos` / `rot` (degrees, same convention as node `.rot`) in the
/// declaring scene's coordinate frame. Links declared by a linked scene nest (their mounts compose).
///
/// While a link is live the engine publishes these (non-persistent) state vars, usable from
/// `when` conditions and expressions in both the host and the linked scene:
///   `<name>_loading`  1 while the load stage runs
///   `<name>_ready`    1 once stitched (or always for `resident` links)
///   `<name>_offline`  1 when the linked scene file is missing, i.e. the link is not connected
///   `<name>_rejected` 1 for ~2s after a summon was rejected
///   `<name>_here`     1 for ~2s after summoning a `resident` link
///   `<name>_progress` 0..1 load-stage progress
///   `<name>_doors`    0..1 smoothed "doors open" value, rises once the link is stitched
pub const AddonLink = struct {
    name: []const u8,
    label: []const u8 = "",
    /// Scene path relative to the declaring scene. Empty when `resident`.
    scene: []const u8 = "",
    pos: m.Vec3 = m.Vec3.zero,
    rot: m.Vec3 = m.Vec3.zero,
    /// Already part of the declaring scene (e.g. the deck the lift is currently docked at):
    /// reported as ready without loading anything.
    resident: bool = false,
    /// Optional state var; while it is >= 0.5 the link's `.approach` lane is closed (e.g. a closed door),
    /// so the player can't walk through it. The linked scene's own floor stays walkable.
    closed_var: []const u8 = "",
    /// Minimum duration of the load stage (e.g. the car travelling to you), seconds.
    min_load_sec: f32 = 2.4,
    /// Load and stitch as soon as the link is registered (the skiff cockpit, like a car that is already here).
    auto: bool = false,
    /// Extra walkable floor (declaring scene's frame) that opens up once the link is stitched,
    /// bridging the host's walkable area to the linked scene's own `camera.bounds`.
    has_approach: bool = false,
    approach: WalkRect = .{ .min_x = 0, .max_x = 0, .min_z = 0, .max_z = 0 },
};

pub const RemoteAnchor = enum(u8) {
    /// Fixed mount at `.pos` / `.rot` in the declaring scene.
    fixed = 0,
    /// Orbit a point along the scene's planet sky direction (window distant LOD).
    planet = 1,
};

/// Distant / LOD scene props auto-loaded into a host (no summon pad, no walkable floors).
/// Used for Quincy's Trading Post far LOD outside DEEP-89 windows.
pub const RemoteDef = struct {
    name: []const u8,
    label: []const u8 = "",
    scene: []const u8 = "",
    pos: m.Vec3 = m.Vec3.zero,
    rot: m.Vec3 = m.Vec3.zero,
    anchor: RemoteAnchor = .fixed,
    /// Orbital period in in-game hours (planet-anchored remotes).
    orbit_period_h: f32 = 10.7,
    /// Sky-space radius scale relative to a unit planet direction vector.
    orbit_radius_scale: f32 = 1.35,
    /// Vertical offset in sky-space units.
    orbit_elevation: f32 = 0.08,
    /// Begin loading as soon as the host scene is entered.
    auto: bool = true,
    min_load_sec: f32 = 0.4,
};

/// City tile-grid host metadata (Quincy's Trading Post hub).
pub const TileGridDef = struct {
    /// Filename prefix, e.g. "quincy" → `quincy-0-0.dfs`.
    prefix: []const u8 = "",
    /// Edge length of one square tile in metres.
    tile_size: f32 = 80.0,
    /// Symmetric fallback extent (also populates min_x..max_y when symmetric).
    max_abs: i32 = 8,
    min_x: i32 = -8,
    max_x: i32 = 8,
    min_y: i32 = -8,
    max_y: i32 = 8,
};

/// One planar mirror surface in the workspace. Its matching material uses `.pattern = .mirror`.
pub const MirrorDef = struct {
    pos: m.Vec3 = m.Vec3.zero,
    normal: m.Vec3 = m.Vec3.init(0, 0, 1),
};

pub const Scene = struct {
    arena: std.heap.ArenaAllocator,
    name: []const u8 = "Untitled Workspace",
    description: []const u8 = "",
    duration: f32 = 24.0,
    loop: bool = true,
    camera: cam_mod.CameraSpec = .{},
    spawns: []const SpawnDef = &.{},
    controls: []const ControlDef = &.{},
    computers: []const ComputerDef = &.{},
    protocol: ?ProtocolSpec = null,
    /// Extra walkable floor (this scene's frame), unioned with `camera.bounds`. Lets an interior with
    /// furniture be walkable without a single big box. Also used when this scene is stitched in as an add-on.
    walkable: []const WalkRect = &.{},
    addons: []const AddonLink = &.{},
    remotes: []const RemoteDef = &.{},
    /// When set, the hub streams `prefix-<x>-<y>.dfs` tiles in a 3×3 ring around the player.
    tile_grid: ?TileGridDef = null,
    mirror: ?MirrorDef = null,
    glances: []const GlanceDef = &.{},
    vars: []const VarDef = &.{},
    /// Runtime-only integrated variables (fill/drain pumps). Never persisted.
    sims: []const SimVar = &.{},
    environment: Environment = .{},
    materials: []const Material = &.{},
    lights: []const PointLight = &.{},
    prefabs: []const PrefabDef = &.{},
    nodes: []const SceneNode = &.{},

    pub fn deinit(self: *Scene) void {
        self.arena.deinit();
    }

    pub fn findPrefab(self: *const Scene, name: []const u8) ?*const SceneNode {
        for (self.prefabs) |*pf| {
            if (std.mem.eql(u8, pf.name, name)) return &pf.node;
        }
        return null;
    }

    pub fn findSpawn(self: *const Scene, name: []const u8) ?*const SpawnDef {
        for (self.spawns) |*sp| {
            if (std.mem.eql(u8, sp.name, name)) return sp;
        }
        return null;
    }

    pub fn findComputerIdx(self: *const Scene, name: []const u8) ?usize {
        if (name.len == 0) return null;
        for (self.computers, 0..) |*cp, idx| {
            if (std.mem.eql(u8, cp.name, name)) return idx;
        }
        return null;
    }

    pub fn findAddon(self: *const Scene, name: []const u8) ?*const AddonLink {
        if (name.len == 0) return null;
        for (self.addons) |*al| {
            if (std.mem.eql(u8, al.name, name)) return al;
        }
        return null;
    }

    pub fn findControlIdx(self: *const Scene, name: []const u8) ?usize {
        if (name.len == 0) return null;
        for (self.controls, 0..) |*ct, idx| {
            if (std.mem.eql(u8, ct.name, name)) return idx;
        }
        return null;
    }
};

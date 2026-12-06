//! Smoke phase: Quincy hub, all 60 city tiles (12x5), all 32 enterable building interiors,
//! subterranean maglev subway (`y = -8m`), 16-Dreadnaught Spaceport Megawarehouse, conveyor
//! launch system, edge-of-city robotic grapple/defense arms, crash barricade, and Dreadnaught bridge.

const std = @import("std");
const lib = @import("space_lib");
const lift = @import("lift_phase.zig");
const m = lib.math;
const Camera = lib.Camera;
const addon = lib.addon;
const vehicle = lib.vehicle;
const tiles = lib.tiles;
const spaceport = lib.spaceport;

const Env = lift.Env;
const check = lift.check;

const interior_slugs = [_][]const u8{
    "harbor_customs",
    "pilots_lounge",
    "renn_museum",
    "bank_clearinghouse",
    "spice_caravanserai",
    "ship_chandler",
    "guild_brokerage",
    "cartography_office",
    "noodle_izakaya",
    "carpet_bazaar",
    "cyber_repair",
    "antiquities_vault",
    "roastery_cafe",
    "ceramics_kiln",
    "night_arcade",
    "syndicate_boardroom",
    "law_notary",
    "assay_lab",
    "comms_relay",
    "watchmaker_atelier",
    "skyline_club",
    "refinery_control",
    "foundry_workshop",
    "customs_warehouse",
    "power_substation",
    "dockmaster_berth",
    "medbay_clinic",
    "hydroponics_lab",
    "capsule_hotel",
    "laundromat",
    "botanical_teahouse",
    "transit_archive",
    "job_agency",
};

fn stepUntilReady(
    env: Env,
    links: *addon.LinkSet,
    hub: *const lib.model.Scene,
    hub_comp: *const lib.evaluator.CompiledWorkspace,
    state: *lib.state.StateStore,
    min_ready: usize,
) usize {
    var frames: usize = 0;
    var ready_n: usize = 0;
    while (frames < 500) : (frames += 1) {
        _ = links.step(env.io, 0.05, hub, hub_comp, state);
        state.step(0.05);
        ready_n = 0;
        for (links.links.items) |*l| {
            if (l.stage == .ready) ready_n += 1;
        }
        if (ready_n >= min_ready) break;
    }
    return ready_n;
}

fn stepUntilLinkReady(
    env: Env,
    links: *addon.LinkSet,
    hub: *const lib.model.Scene,
    hub_comp: *const lib.evaluator.CompiledWorkspace,
    state: *lib.state.StateStore,
    name: []const u8,
) bool {
    var frames: usize = 0;
    while (frames < 500) : (frames += 1) {
        _ = links.step(env.io, 0.05, hub, hub_comp, state);
        state.step(0.05);
        if (links.stageOf(name) == .ready) return true;
    }
    return links.stageOf(name) == .ready;
}

fn syncWalkBounds(cam: *Camera, links: *const addon.LinkSet, state: *const lib.state.StateStore) void {
    cam.seated_ctrl.extra_count = links.walkRects(state, &cam.seated_ctrl.extra_bounds);
}

fn walkToward(cam: *Camera, tx: f32, tz: f32, max_sec: f32) bool {
    var elapsed: f32 = 0.0;
    while (elapsed < max_sec) : (elapsed += 0.05) {
        const p = cam.cur_pose.pos;
        const dx = tx - p.x;
        const dz = tz - p.z;
        if (dx * dx + dz * dz <= 0.85 * 0.85) return true;
        cam.seated_ctrl.yaw = std.math.atan2(-dx, -dz);
        cam.update(&.{ .move_fwd = 1.0, .boost = true, .viewport_h = 800 }, 0.05);
    }
    const p = cam.cur_pose.pos;
    const dx = tx - p.x;
    const dz = tz - p.z;
    return (dx * dx + dz * dz) <= 1.25 * 1.25;
}

fn verifyBerthReachable(env: Env, sc: *const lib.model.Scene, cam: *const Camera, ctrl_name: []const u8, expected_floor_y: f32) void {
    const idx = sc.findControlIdx(ctrl_name) orelse {
        check(env, false, "berth control '{s}' exists in composite scene", .{ctrl_name});
        return;
    };
    const ctrl = sc.controls[idx];
    const eye = cam.cur_pose.pos;
    const delta = eye.sub(ctrl.pos);
    const dist = delta.len();
    const normal_ok = if (ctrl.normal.lenSq() > 0.001) delta.dot(ctrl.normal) > 0.2 else true;
    const floor_ok = @abs(cam.seated_ctrl.floor_y - expected_floor_y) <= 0.35;
    check(
        env,
        dist <= ctrl.max_distance and normal_ok and floor_ok,
        "catwalk reaches '{s}' cleanly (dist={d:.2}m <= {d:.1}m, floor_y={d:.2})",
        .{ ctrl_name, dist, ctrl.max_distance, cam.seated_ctrl.floor_y },
    );
}

pub fn run(env: Env) !void {
    const gpa = env.gpa;

    var hub = try lift.loadScene(env, "workspaces/quincy_hub.dfs");
    defer hub.deinit();
    check(env, hub.tile_grid != null, "quincy hub declares tile_grid", .{});
    if (hub.tile_grid) |g| {
        check(env, g.min_x == -3 and g.max_x == 8 and g.min_y == -2 and g.max_y == 2, "quincy tile_grid spans 12x5 sectors (-3..8 x -2..2)", .{});
    }
    check(env, hub.findAddon("city_subway") != null, "quincy hub mounts city_subway add-on", .{});
    check(env, hub.findAddon("city_spaceport") != null, "quincy hub mounts city_spaceport add-on", .{});
    check(env, hub.findControlIdx("use_fuel_kiosk") != null, "fuel kiosk control exists", .{});
    check(env, hub.findControlIdx("board_skiff_quincy") != null, "unchanged Founder's Apron skiff berth exists", .{});
    check(env, hub.findControlIdx("launch_to_space") != null, "apron launch exists", .{});

    const plaque_ok = blk: {
        for (hub.nodes) |n| {
            if (std.mem.eql(u8, n.name, "quincy_renn_plaque")) break :blk true;
        }
        break :blk false;
    };
    check(env, plaque_ok, "Quincy Renn honor plaque present", .{});

    // 1. Verify all 60 streamed 12×5 city tiles parse & compile cleanly and register all 32 enterable buildings.
    var total_structures: usize = 0;
    var total_enterable_addons: usize = 0;
    var max_tile_nodes: usize = 0;
    var tz: i32 = -2;
    while (tz <= 2) : (tz += 1) {
        var tx: i32 = -3;
        while (tx <= 8) : (tx += 1) {
            var path_buf: [64]u8 = undefined;
            const path = try std.fmt.bufPrint(&path_buf, "workspaces/quincy-{d}-{d}.dfs", .{ tx, tz });
            var t_sc = try lift.loadScene(env, path);
            defer t_sc.deinit();
            check(env, t_sc.camera.far >= 400.0, "{s} far plane >= 400", .{path});
            var t_comp = try lib.evaluator.compileWorkspace(gpa, &t_sc);
            defer t_comp.deinit();
            max_tile_nodes = @max(max_tile_nodes, t_comp.runtime_nodes.len);
            total_enterable_addons += t_sc.addons.len;
            for (t_sc.nodes) |n| {
                if (std.mem.startsWith(u8, n.name, "bldg_") or
                    std.mem.startsWith(u8, n.name, "berth_") or
                    std.mem.startsWith(u8, n.name, "enterable_"))
                {
                    total_structures += 1;
                } else if (std.mem.eql(u8, n.name, "district_infrastructure")) {
                    for (n.children) |ch| {
                        if (std.mem.startsWith(u8, ch.name, "stall_")) total_structures += 1;
                    }
                }
            }
        }
    }
    check(env, total_structures >= 750, "Quincy 12x5 city spans hundreds of buildings/structures (got {d})", .{total_structures});
    check(env, total_enterable_addons == 33, "city tiles wire all 33 enterable building add-ons (got {d})", .{total_enterable_addons});
    check(env, max_tile_nodes <= 650, "individual city tiles stay lightweight for clean streaming (max {d} nodes)", .{max_tile_nodes});

    // 2. Verify all 32 standalone/stitchable interior `.dfs` files parse & compile cleanly with interactive controls.
    for (interior_slugs) |slug| {
        var ipath_buf: [96]u8 = undefined;
        const ipath = try std.fmt.bufPrint(&ipath_buf, "workspaces/quincy_int_{s}.dfs", .{slug});
        var isc = try lift.loadScene(env, ipath);
        defer isc.deinit();
        var icomp = try lib.evaluator.compileWorkspace(gpa, &isc);
        defer icomp.deinit();
        check(env, isc.controls.len >= 4 and isc.computers.len >= 1, "{s} has interactive controls & terminal", .{ipath});
    }

    // 2b. Verify standalone compilation of 16-Dreadnaught Spaceport, Pilotable Dreadnaught Bridge, and Subway!
    var sp_sc = try lift.loadScene(env, "workspaces/quincy_spaceport_macro.dfs");
    defer sp_sc.deinit();
    var sp_comp = try lib.evaluator.compileWorkspace(gpa, &sp_sc);
    defer sp_comp.deinit();
    check(env, sp_sc.findControlIdx("board_dreadnaught_l1") != null and sp_sc.findControlIdx("board_dreadnaught_u2") != null, "spaceport exposes Dreadnaught boarding gantries on both heavy decks", .{});

    var dread_sc = try lift.loadScene(env, "workspaces/dreadnaught_bridge.dfs");
    defer dread_sc.deinit();
    var dread_comp = try lib.evaluator.compileWorkspace(gpa, &dread_sc);
    defer dread_comp.deinit();
    check(env, env.renderer.uploadDreadMesh(dread_comp.vertices, dread_comp.indices), "upload Dreadnaught destroyer + bridge mesh", .{});

    // Close-up GPU verification of the hollow quad fusion bells, central aerospike meganozzle & perimeter micro-nozzle rings!
    if (env.renderer.uploadWorkspaceMesh(dread_comp.vertices, dread_comp.indices)) {
        var eng_state = lib.state.StateStore.init(gpa);
        defer eng_state.deinit();
        try eng_state.setRuntime("skiff_throttle", 0.0, true);
        try eng_state.setRuntime("skiff_main_jet", 0.0, true);
        try eng_state.setRuntime("skiff_retro_jet", 0.0, true);
        var ecam = Camera{};
        ecam.setFromSpec(dread_sc.camera, true);
        ecam.active_mode = .fly;
        ecam.cur_pose = @TypeOf(ecam.cur_pose).fromLookAt(m.Vec3.init(5.4, 8.4, 30.8), m.Vec3.init(3.4, 6.4, 18.0), 54.0);
        ecam.goal_pose = ecam.cur_pose;
        try lift.shot(env, "98_dreadnaught_engine_nozzles", &dread_sc, &dread_comp, &ecam, &eng_state, 4.0, null, 0.015);

        try eng_state.setRuntime("skiff_throttle", 0.85, true);
        try eng_state.setRuntime("skiff_main_jet", 0.90, true);
        ecam.cur_pose = @TypeOf(ecam.cur_pose).fromLookAt(m.Vec3.init(11.5, 9.8, 35.5), m.Vec3.init(1.2, 6.0, 18.5), 56.0);
        ecam.goal_pose = ecam.cur_pose;
        try lift.shot(env, "98b_dreadnaught_engine_burn", &dread_sc, &dread_comp, &ecam, &eng_state, 4.2, null, 0.015);
    }

    var sub_sc = try lift.loadScene(env, "workspaces/quincy_subway.dfs");
    defer sub_sc.deinit();
    var sub_comp = try lib.evaluator.compileWorkspace(gpa, &sub_sc);
    defer sub_comp.deinit();
    check(env, sub_sc.controls.len >= 8, "quincy_subway exposes platform & metro controls", .{});

    var state = lib.state.StateStore.init(gpa);
    defer state.deinit();
    vehicle.seedEconomy(&state);

    var sp_state = spaceport.SpaceportState{};
    var sub_state = spaceport.SubwayState{};
    sp_state.publishRuntime(&state);
    sub_state.publishRuntime(&state);

    var links = addon.LinkSet.init(gpa);
    defer links.deinit();
    links.reset(env.io, &hub, "workspaces/quincy_hub.dfs", &state);

    var hub_comp = try lib.evaluator.compileWorkspace(gpa, &hub);
    defer hub_comp.deinit();

    var streamer = tiles.TileStreamer.init(gpa);
    const grid = hub.tile_grid.?;

    // 3. Centre 3×3 ring around (0, 0) -> skiff_cockpit + city_subway + city_spaceport + 9 tiles = 12 ready links
    streamer.update(env.io, &links, &state, grid, "workspaces/quincy_hub.dfs", m.Vec3.init(0, 1.58, 0));
    const ready_center = stepUntilReady(env, &links, &hub, &hub_comp, &state, 12);
    check(env, ready_center >= 12, "centre 3x3 city ring + cockpit + subway + spaceport stitched (got {d})", .{ready_center});
    var sf: usize = 0;
    while (sf < 30) : (sf += 1) state.step(0.05);

    if (links.composite) |*comp_set| {
        check(env, comp_set.compiled.runtime_nodes.len < 9000, "stitched 3x3 ring + subway + spaceport fits comfortably under MAX_NODES (got {d})", .{comp_set.compiled.runtime_nodes.len});
        check(env, env.renderer.uploadWorkspaceMesh(comp_set.compiled.vertices, comp_set.compiled.indices), "upload centre city composite", .{});

        var cam = Camera{};
        lift.placeCamera(&cam, &comp_set.scene, 0.0, 22.5, 0.0, 4.0);
        try lift.shot(env, "80_quincy_apron_hub", &comp_set.scene, &comp_set.compiled, &cam, &state, 3.2, null, 0.03);

        cam.setFromSpec(comp_set.scene.camera, true);
        cam.active_mode = .fly;
        cam.cur_pose = @TypeOf(cam.cur_pose).fromLookAt(m.Vec3.init(-68.0, 74.0, 118.0), m.Vec3.init(115.0, 18.0, -8.0), 62.0);
        cam.goal_pose = cam.cur_pose;
        try lift.shot(env, "84_quincy_aerial_skyline", &comp_set.scene, &comp_set.compiled, &cam, &state, 4.5, null, 0.03);

        // 3b. Exercise descending Founder's Apron Subway Headhouse stairwell (`x=20.3, z=-4.5 -> -19.5`) down to `y = -8.0m`!
        lift.placeCamera(&cam, &comp_set.scene, 20.3, -4.2, 0.0, -8.0);
        syncWalkBounds(&cam, &links, &state);
        var st_t: f32 = 0.0;
        while (st_t < 5.5) : (st_t += 0.05) {
            cam.update(&.{ .move_fwd = 1.0, .viewport_h = 800 }, 0.05);
        }
        check(env, cam.seated_ctrl.floor_y <= -7.85 and cam.cur_pose.pos.z <= -17.8, "walked down Apron Subway stairwell to y=-8m platform (floor_y={d:.2}, z={d:.2})", .{ cam.seated_ctrl.floor_y, cam.cur_pose.pos.z });

        // Render shot 91: Underground Central Apron Subway Station (`y = -8.0m`) with docked EW Express Maglev Train!
        sub_state.ew.pos = 14.0;
        sub_state.ew.doors_anim = 1.0;
        sub_state.ns.pos = -22.0;
        sub_state.ns.doors_anim = 1.0;
        sub_state.publishRuntime(&state);
        cam.active_mode = .fly;
        cam.cur_pose = @TypeOf(cam.cur_pose).fromLookAt(m.Vec3.init(-4.5, -5.95, -19.2), m.Vec3.init(18.0, -6.35, -25.0), 64.0);
        cam.goal_pose = cam.cur_pose;
        try lift.shot(env, "91_quincy_subway_station", &comp_set.scene, &comp_set.compiled, &cam, &state, 5.0, null, 0.02);

        // Render shot 91b: Grade-separated Line B (-14m) Central Apron Transfer Station & NS Loop Train!
        cam.cur_pose = @TypeOf(cam.cur_pose).fromLookAt(m.Vec3.init(-14.2, -12.1, -6.0), m.Vec3.init(-18.6, -12.5, -24.0), 64.0);
        cam.goal_pose = cam.cur_pose;
        try lift.shot(env, "91b_quincy_subway_ns_level", &comp_set.scene, &comp_set.compiled, &cam, &state, 5.0, null, 0.02);

        // 3c. Exercise walking straight into the real EW running tunnel past the platform end (x = 16 -> > 45 at z = -25.2)!
        lift.placeCamera(&cam, &comp_set.scene, 16.0, -25.2, -90.0, -2.0);
        cam.seated_ctrl.setFloorElevation(spaceport.SUBWAY_FLOOR_Y);
        syncWalkBounds(&cam, &links, &state);
        var tun_t: f32 = 0.0;
        while (tun_t < 10.0) : (tun_t += 0.05) {
            cam.update(&.{ .move_fwd = 1.0, .viewport_h = 800 }, 0.05);
        }
        check(env, cam.cur_pose.pos.x >= 45.0 and @abs(cam.seated_ctrl.floor_y - spaceport.SUBWAY_FLOOR_Y) < 0.2, "walked down EW running tunnel past station platform (x={d:.1}, floor_y={d:.2})", .{ cam.cur_pose.pos.x, cam.seated_ctrl.floor_y });

        // 3d. Exercise descending the Central Apron Line A (-8m) -> Line B (-14m) transfer stairwell!
        lift.placeCamera(&cam, &comp_set.scene, -12.0, -17.5, 180.0, -8.0);
        cam.seated_ctrl.setFloorElevation(spaceport.SUBWAY_FLOOR_Y);
        syncWalkBounds(&cam, &links, &state);
        var xfer_t: f32 = 0.0;
        while (xfer_t < 5.5) : (xfer_t += 0.05) {
            cam.update(&.{ .move_fwd = 1.0, .viewport_h = 800 }, 0.05);
        }
        check(env, cam.seated_ctrl.floor_y <= -13.85 and cam.cur_pose.pos.z >= -5.6, "walked down Line A -> Line B transfer stair to y=-14m (floor_y={d:.2}, z={d:.2})", .{ cam.seated_ctrl.floor_y, cam.cur_pose.pos.z });

        // Exercise riding the EW Express Maglev Train underground from Central Apron (`x = 16`) right to the Spaceport Warehouse (`x = 320`)!
        var rider_pos = m.Vec3.init(16.0, -6.42, spaceport.EW_TRACK_Z);
        sub_state.ew.pos = 16.0;
        sub_state.ew.cur_stop = 1;
        sub_state.ew.requestStop(3, 3);
        var ride_t: f32 = 0.0;
        while (ride_t < 24.0) : (ride_t += 0.05) {
            const sub_res = sub_state.step(rider_pos, spaceport.SUBWAY_FLOOR_Y, 0.05);
            rider_pos.x += sub_res.carry_dx;
            rider_pos.z += sub_res.carry_dz;
            if (sub_state.ew.cur_stop == 3 and sub_state.ew.doors_anim > 0.85) break;
        }
        check(env, @abs(rider_pos.x - 320.0) < 2.0 and sub_state.ew.cur_stop == 3, "maglev subway physically carries rider underground to Spaceport Terminal (x={d:.1})", .{rider_pos.x});

        // 4. Test entering The Apogee Pilots' Lounge (`qtp_pilots_lounge` on tile 0,0 at doorway (7.80, 0, 30.20) facing -X):
        check(env, std.mem.eql(u8, links.scopeAt(3.5, 30.2, false), ""), "street outside building uses host scope", .{});
        lift.placeCamera(&cam, &comp_set.scene, 3.5, 30.2, -90.0, 2.0);
        syncWalkBounds(&cam, &links, &state);
        try lift.shot(env, "85_quincy_pilots_lounge_door", &comp_set.scene, &comp_set.compiled, &cam, &state, 4.0, "enter_qtp_pilots_lounge", 0.03);

        // Closed door stops the player on the sidewalk before the x = 7.80 doorway (7.35 bound + 0.07 neck offset = 7.42)
        const stopped_x = lift.walkAhead(&cam, 2.0);
        check(env, stopped_x <= 7.50, "closed storefront door stops player on sidewalk (x={d:.2})", .{stopped_x});

        // Press door pad -> summon `qtp_pilots_lounge` -> stitch -> doors glide open -> walk right inside!
        const enter_idx = comp_set.scene.findControlIdx("enter_qtp_pilots_lounge").?;
        const eff = try lib.protocol.activateControl(&comp_set.scene, enter_idx, &state);
        check(env, eff == .summon_link, "pressing storefront pad triggers summon_link", .{});
        check(env, links.summon("qtp_pilots_lounge", &state) == .started, "summoning Pilots' Lounge starts interior load", .{});
    }

    check(env, stepUntilLinkReady(env, &links, &hub, &hub_comp, &state, "qtp_pilots_lounge"), "qtp_pilots_lounge stitched", .{});
    sf = 0;
    while (sf < 35) : (sf += 1) state.step(0.05);

    if (links.composite) |*comp_set| {
        _ = env.renderer.uploadWorkspaceMesh(comp_set.compiled.vertices, comp_set.compiled.indices);
        var cam = Camera{};
        lift.placeCamera(&cam, &comp_set.scene, 6.2, 30.2, -90.0, 0.0);
        syncWalkBounds(&cam, &links, &state);
        const inside_x = lift.walkAhead(&cam, 2.2);
        check(env, inside_x > 10.5, "walked from street through open door into Pilots' Lounge (x={d:.2})", .{inside_x});
        check(env, std.mem.eql(u8, links.scopeAt(inside_x, 30.2, false), "qtp_pilots_lounge"), "scope switches to qtp_pilots_lounge inside room", .{});

        lift.placeCamera(&cam, &comp_set.scene, 9.6, 29.5, -112.0, -4.0);
        try lift.shot(env, "86_quincy_inside_pilots_lounge", &comp_set.scene, &comp_set.compiled, &cam, &state, 5.2, null, 0.03);
    }

    // 4b. Test entering downtown Quincy Job Agency (`qtp_job_agency` on tile 0,0 across from Pilots' Lounge at (-7.80, 0, 30.20) facing +X):
    lib.jobs.seedDefaults(&state);
    lib.bank.seedDefaults(&state);
    check(env, links.summon("qtp_job_agency", &state) == .started, "summoning Quincy Job Agency starts interior load", .{});
    check(env, stepUntilLinkReady(env, &links, &hub, &hub_comp, &state, "qtp_job_agency"), "qtp_job_agency stitched", .{});
    sf = 0;
    while (sf < 35) : (sf += 1) state.step(0.05);

    if (links.composite) |*comp_set| {
        _ = env.renderer.uploadWorkspaceMesh(comp_set.compiled.vertices, comp_set.compiled.indices);
        var cam = Camera{};
        lift.placeCamera(&cam, &comp_set.scene, -6.2, 30.2, 90.0, 0.0);
        syncWalkBounds(&cam, &links, &state);
        const agency_x = lift.walkAhead(&cam, 2.2);
        check(env, agency_x < -10.0, "walked from street through open door into Quincy Job Agency (x={d:.2})", .{agency_x});
        check(env, std.mem.eql(u8, links.scopeAt(agency_x, 30.2, false), "qtp_job_agency"), "scope switches to qtp_job_agency inside job agency", .{});

        const term_idx = comp_set.scene.findComputerIdx("qtp_job_agency_comp") orelse 9999;
        check(env, term_idx < comp_set.scene.computers.len, "job agency dispatch terminal present in composite", .{});
        if (term_idx < comp_set.scene.computers.len) {
            check(env, comp_set.scene.computers[term_idx].actions.len == lib.jobs.JOB_COUNT, "job agency lists all 8 city contracts", .{});
            // Accept Job 1 via the terminal action -> verify beacon & payout loop.
            _ = try lib.protocol.executeComputerAction(&comp_set.scene, term_idx, 0, &state);
            const acc = lib.jobs.step(&state, 0.05);
            check(env, acc.kind == .accepted and acc.job_id == 1, "selecting contract 1 activates job beacon", .{});
            if (lib.jobs.activeBeacon(&state)) |jb| {
                check(env, std.mem.eql(u8, jb.venue_label, "FREEPORT CUSTOMS HALL") and jb.payout == 40, "job 1 beacon points to Freeport Customs Hall (+40 cr)", .{});
            } else {
                check(env, false, "job 1 active beacon present", .{});
            }
            const before_cr = state.getOrDefault(vehicle.CREDITS_VAR, vehicle.START_CREDITS);
            try state.setEx("qtp_harbor_customs_act", 1.0, true);
            const done = lib.jobs.step(&state, 0.05);
            check(env, done.kind == .completed and done.payout == 40, "completing customs audit triggers job payout", .{});
            check(env, state.getOrDefault(vehicle.CREDITS_VAR, 0.0) >= before_cr + 39.5, "credits credited after job completion", .{});
        }

        lift.placeCamera(&cam, &comp_set.scene, -9.6, 30.2, 90.0, -3.0);
        try lift.shot(env, "86b_quincy_inside_job_agency", &comp_set.scene, &comp_set.compiled, &cam, &state, 5.2, null, 0.03);
    }

    // Summon & render Saffron House (tile 0,1), Renn Museum (tile 0,-1), and Credit Clearinghouse (tile 0,-1)
    _ = links.summon("qtp_spice_caravanserai", &state);
    _ = links.summon("qtp_renn_museum", &state);
    _ = links.summon("qtp_bank_clearinghouse", &state);
    _ = stepUntilLinkReady(env, &links, &hub, &hub_comp, &state, "qtp_spice_caravanserai");
    _ = stepUntilLinkReady(env, &links, &hub, &hub_comp, &state, "qtp_renn_museum");
    _ = stepUntilLinkReady(env, &links, &hub, &hub_comp, &state, "qtp_bank_clearinghouse");
    sf = 0;
    while (sf < 30) : (sf += 1) state.step(0.05);

    if (links.composite) |*comp_set| {
        _ = env.renderer.uploadWorkspaceMesh(comp_set.compiled.vertices, comp_set.compiled.indices);
        var cam = Camera{};
        lift.placeCamera(&cam, &comp_set.scene, 9.5, 66.4, -90.0, -5.0);
        try lift.shot(env, "87_quincy_inside_saffron_house", &comp_set.scene, &comp_set.compiled, &cam, &state, 6.0, null, 0.03);

        lift.placeCamera(&cam, &comp_set.scene, 9.5, -66.4, -90.0, -3.0);
        try lift.shot(env, "89_quincy_inside_bank_clearinghouse", &comp_set.scene, &comp_set.compiled, &cam, &state, 6.4, null, 0.03);

        lift.placeCamera(&cam, &comp_set.scene, -9.5, -66.4, 90.0, -5.0);
        try lift.shot(env, "90_quincy_inside_renn_museum", &comp_set.scene, &comp_set.compiled, &cam, &state, 6.8, null, 0.03);
    }

    // 5. Stream Southeast to (1, 1) -> summon Starlight Arcade!
    streamer.update(env.io, &links, &state, grid, "workspaces/quincy_hub.dfs", m.Vec3.init(80.0, 1.58, 80.0));
    _ = stepUntilLinkReady(env, &links, &hub, &hub_comp, &state, "tile_quincy_2_1");
    check(env, links.summon("qtp_night_arcade", &state) == .started, "summoning Starlight Vector Arcade starts load", .{});
    _ = stepUntilLinkReady(env, &links, &hub, &hub_comp, &state, "qtp_night_arcade");
    sf = 0;
    while (sf < 30) : (sf += 1) state.step(0.05);
    if (links.composite) |*comp_set| {
        _ = env.renderer.uploadWorkspaceMesh(comp_set.compiled.vertices, comp_set.compiled.indices);
        var cam = Camera{};
        lift.placeCamera(&cam, &comp_set.scene, 80.0, 112.0, 8.0, 7.0);
        try lift.shot(env, "81_quincy_grand_souk", &comp_set.scene, &comp_set.compiled, &cam, &state, 5.0, null, 0.03);

        lift.placeCamera(&cam, &comp_set.scene, 150.4, 66.4, 90.0, -4.0);
        try lift.shot(env, "88_quincy_inside_starlight_arcade", &comp_set.scene, &comp_set.compiled, &cam, &state, 5.6, null, 0.03);
    }

    // 6. Stream West into the Freehold Guild Spires & Skybridges (tile -1, 0)
    streamer.update(env.io, &links, &state, grid, "workspaces/quincy_hub.dfs", m.Vec3.init(-80.0, 1.58, 0.0));
    _ = stepUntilLinkReady(env, &links, &hub, &hub_comp, &state, "tile_quincy_-2_0");
    if (links.composite) |*comp_set| {
        _ = env.renderer.uploadWorkspaceMesh(comp_set.compiled.vertices, comp_set.compiled.indices);
        var cam = Camera{};
        lift.placeCamera(&cam, &comp_set.scene, -80.0, 26.0, -6.0, 14.0);
        try lift.shot(env, "82_quincy_guild_spires", &comp_set.scene, &comp_set.compiled, &cam, &state, 6.2, null, 0.03);
    }

    // 7. Stream Mid-East to the Deuterium Refinery Sector (tile 2, 0)
    streamer.update(env.io, &links, &state, grid, "workspaces/quincy_hub.dfs", m.Vec3.init(160.0, 1.58, 0.0));
    _ = stepUntilLinkReady(env, &links, &hub, &hub_comp, &state, "tile_quincy_2_0");
    if (links.composite) |*comp_set| {
        _ = env.renderer.uploadWorkspaceMesh(comp_set.compiled.vertices, comp_set.compiled.indices);
        var cam = Camera{};
        lift.placeCamera(&cam, &comp_set.scene, 132.0, -2.0, -82.0, 9.0);
        try lift.shot(env, "83_quincy_refinery_rim", &comp_set.scene, &comp_set.compiled, &cam, &state, 7.4, null, 0.03);
    }

    // 8. Stream East into the Double-Decker 16-Dreadnaught Spaceport Megawarehouse (tiles 4..6, -1..1)!
    streamer.update(env.io, &links, &state, grid, "workspaces/quincy_hub.dfs", m.Vec3.init(420.0, 16.0, 0.0));
    _ = stepUntilLinkReady(env, &links, &hub, &hub_comp, &state, "tile_quincy_5_0");
    _ = stepUntilLinkReady(env, &links, &hub, &hub_comp, &state, "tile_quincy_6_0");

    // Exercise Spaceport Conveyor -> Edge-of-City Robotic Arms -> Auto-Release -> Slow Auto-Catch -> Crash Barricade!
    var sp_test = spaceport.SpaceportState{};
    const bay_eye = sp_test.boardStagedDreadnaught(1);
    check(env, sp_test.startConveyorOutbound(), "engaged outbound conveyor sled for staged 112m Dreadnaught", .{});
    var started_arm_capture = false;
    var cur_eye = bay_eye;
    var cf: usize = 0;
    while (cf < 220) : (cf += 1) {
        const res = sp_test.step(.{
            .pos_qtp = cur_eye,
            .fwd = m.Vec3.init(1, 0, 0),
            .airspeed = 0,
            .throttle = 0,
            .move_fwd = 0,
            .move_right = 0,
            .move_up = 0,
            .boost = false,
            .ang_vel_pitch = 0,
            .ang_vel_roll = 0,
            .craft = .dreadnaught,
        }, 0.05);
        if (res.override_pos_qtp) |p| cur_eye = p;
        if (res.action == .capture_started) started_arm_capture = true;
    }
    var arm_caught = false;
    cf = 0;
    while (cf < 1800) : (cf += 1) {
        const res = sp_test.step(.{
            .pos_qtp = cur_eye,
            .fwd = m.Vec3.init(1, 0, 0),
            .airspeed = 0,
            .throttle = 0,
            .move_fwd = 0,
            .move_right = 0,
            .move_up = 0,
            .boost = false,
            .ang_vel_pitch = 0,
            .ang_vel_roll = 0,
            .craft = .dreadnaught,
        }, 0.05);
        if (res.override_pos_qtp) |p| cur_eye = p;
        if (res.action == .auto_caught) {
            arm_caught = true;
            break;
        }
    }
    for (0..20) |_| _ = sp_test.step(null, 0.05);
    check(env, started_arm_capture and arm_caught and sp_test.held_dock != null and sp_test.arm_clamp_anim > 0.9, "conveyor delivers Dreadnaught through the full timed robot-arm catch sequence", .{});

    // Intentional thrust input auto-releases robotic arms!
    const rel_res = sp_test.step(.{
        .pos_qtp = cur_eye,
        .fwd = m.Vec3.init(1, 0, 0),
        .airspeed = 0,
        .throttle = 0.45,
        .move_fwd = 0,
        .move_right = 0,
        .move_up = 1.0,
        .boost = false,
        .ang_vel_pitch = 0,
        .ang_vel_roll = 0,
        .craft = .dreadnaught,
    }, 0.05);
    check(env, rel_res.action == .auto_released and sp_test.held_dock == null, "robotic arms auto-release on intentional pilot movement", .{});

    // Clear grace window and verify slow-approach auto-catch on Dock 2 (`(668, 4, 45)`)
    sp_test.release_grace_sec = 0.0;
    const dock2 = spaceport.dockSpec(2);
    const catch_sample = spaceport.ApproachSample{
        .pos_qtp = dock2.holdEye(.skiff).add(m.Vec3.init(5.0, 0.5, -1.0)),
        .fwd = m.Vec3.init(-1, 0, 0),
        .airspeed = 4.2,
        .throttle = 0.0,
        .move_fwd = 0,
        .move_right = 0,
        .move_up = 0,
        .boost = false,
        .ang_vel_pitch = 0.05,
        .ang_vel_roll = 0.05,
        .craft = .skiff,
    };
    var catch_res = sp_test.step(catch_sample, 0.05);
    check(env, catch_res.action == .capture_started, "robotic arms begin deliberate catch/stop/alignment sequence", .{});
    var catch_ticks: usize = 0;
    while (catch_ticks < 1800 and catch_res.action != .auto_caught) : (catch_ticks += 1) {
        catch_res = sp_test.step(catch_sample, 0.05);
    }
    check(env, catch_res.action == .auto_caught and sp_test.held_dock.? == 2, "robotic arms finish the timed catch sequence and hold the incoming ship", .{});

    // Suspected incoming crash triggers full spaceport barricade, crossed defense arms, and repulsor rejection!
    sp_test.held_dock = null;
    sp_test.release_grace_sec = 0.0;
    const crash_res = sp_test.step(.{
        .pos_qtp = m.Vec3.init(695.0, 12.0, -42.0),
        .fwd = m.Vec3.init(-1, 0, 0),
        .airspeed = 26.0,
        .throttle = 0.90,
        .move_fwd = 0,
        .move_right = 0,
        .move_up = 0,
        .boost = true,
        .ang_vel_pitch = 0.4,
        .ang_vel_roll = 0.5,
        .craft = .skiff,
    }, 0.05);
    check(env, crash_res.action == .crash_rejected and sp_test.barricade_active and crash_res.override_fwd != null and crash_res.override_fwd.?.x > 0.5, "suspected crash triggers barricade lockdown and outward repulsor rejection", .{});

    // Dreadnaught return protocol: assigned bay only, stern-first backing with Q (no 180 in bay!)
    sp_test.resetBarricade();
    sp_test.held_dock = null;
    sp_test.release_grace_sec = 0.0;
    sp_test.assigned_return_dock = 1; // Bay 02 (L1-B)
    const wrong_bay_res = sp_test.step(.{
        .pos_qtp = spaceport.dockSpec(0).holdEye(.dreadnaught).add(m.Vec3.init(18.0, 0.0, 0.0)),
        .fwd = m.Vec3.init(1, 0, 0),
        .airspeed = -6.0,
        .throttle = -0.18,
        .move_fwd = 0,
        .move_right = 0,
        .move_up = -1.0,
        .boost = false,
        .ang_vel_pitch = 0,
        .ang_vel_roll = 0,
        .craft = .dreadnaught,
    }, 0.05);
    check(env, wrong_bay_res.action == .wrong_bay_rejected and sp_test.held_dock == null, "hangar rejects Dreadnaught landing in wrong bay", .{});

    const nose_in_res = sp_test.step(.{
        .pos_qtp = spaceport.dockSpec(1).holdEye(.dreadnaught).add(m.Vec3.init(20.0, 0.0, 0.0)),
        .fwd = m.Vec3.init(-1, 0, 0),
        .airspeed = 6.0,
        .throttle = 0.0,
        .move_fwd = 0,
        .move_right = 0,
        .move_up = 0,
        .boost = false,
        .ang_vel_pitch = 0,
        .ang_vel_roll = 0,
        .craft = .dreadnaught,
    }, 0.05);
    check(env, nose_in_res.action == .nose_in_rejected and sp_test.held_dock == null, "hangar rejects nose-in Dreadnaught approach (no 180 flip in arms)", .{});

    const stern_back_res = sp_test.step(.{
        .pos_qtp = spaceport.dockSpec(1).holdEye(.dreadnaught).add(m.Vec3.init(24.0, 0.0, 0.0)),
        .fwd = m.Vec3.init(1, 0, 0),
        .airspeed = -8.0,
        .throttle = -0.22,
        .move_fwd = 0,
        .move_right = 0,
        .move_up = -1.0,
        .boost = false,
        .ang_vel_pitch = 0,
        .ang_vel_roll = 0,
        .craft = .dreadnaught,
    }, 0.05);
    check(env, stern_back_res.action == .capture_started and stern_back_res.dock_idx == 1, "assigned bay arms capture stern-first Dreadnaught backing in with Q", .{});

    if (links.composite) |*comp_set| {
        _ = env.renderer.uploadWorkspaceMesh(comp_set.compiled.vertices, comp_set.compiled.indices);

        // Continuous first-person catwalk tour from Subway Escalator arrival (348, 2.0, 0)
        // visiting ALL 16 Cartridge Berths, both West Concourses, both East Skybridges,
        // the East Rim Observation Pier, and the Master Control Tower!
        {
            var wcam = Camera{};
            lift.placeCamera(&wcam, &comp_set.scene, 348.0, 0.0, -90.0, 0.0);
            syncWalkBounds(&wcam, &links, &state);
            wcam.seated_ctrl.setFloorElevation(2.0);
            wcam.goal_pose = wcam.seated_ctrl.currentPose();
            wcam.cur_pose = wcam.goal_pose;

            // Ascend Central Atrium Ramp -> Deck L1 (y = 16.0m) -> Berths 03 & 04
            check(env, walkToward(&wcam, 398.0, 0.0, 12.0) and @abs(wcam.seated_ctrl.floor_y - 16.0) < 0.35, "climbed Atrium ramp to Deck L1 mezzanine (floor_y={d:.2})", .{wcam.seated_ctrl.floor_y});
            _ = walkToward(&wcam, 398.0, -21.0, 6.0);
            _ = walkToward(&wcam, 383.0, -22.5, 6.0);
            verifyBerthReachable(env, &comp_set.scene, &wcam, "board_dreadnaught_slot_3", 16.0);
            _ = walkToward(&wcam, 533.0, -22.5, 24.0);
            verifyBerthReachable(env, &comp_set.scene, &wcam, "board_dreadnaught_l1", 16.0);

            // Cross L1 East High-Clearance Skybridge (y = 35.5m) over Lane B to North Pier -> Berths 02 & 01
            _ = walkToward(&wcam, 510.0, -20.0, 6.0);
            _ = walkToward(&wcam, 510.0, 0.0, 6.0);
            check(env, walkToward(&wcam, 557.0, 0.0, 12.0) and @abs(wcam.seated_ctrl.floor_y - 35.5) < 0.4, "climbed onto L1 high-clearance East Skybridge (floor_y={d:.2})", .{wcam.seated_ctrl.floor_y});
            _ = walkToward(&wcam, 557.0, -110.0, 22.0);
            _ = walkToward(&wcam, 533.0, -112.5, 8.0);
            verifyBerthReachable(env, &comp_set.scene, &wcam, "board_dreadnaught_slot_2", 16.0);
            _ = walkToward(&wcam, 383.0, -112.5, 24.0);
            verifyBerthReachable(env, &comp_set.scene, &wcam, "board_dreadnaught_slot_1", 16.0);

            // Cross L1 Grand West Concourse (x = 338) to South Pier -> Berths 07 & 08
            _ = walkToward(&wcam, 338.0, -110.0, 10.0);
            _ = walkToward(&wcam, 338.0, 110.0, 34.0);
            _ = walkToward(&wcam, 383.0, 112.5, 10.0);
            verifyBerthReachable(env, &comp_set.scene, &wcam, "board_dreadnaught_slot_7", 16.0);
            _ = walkToward(&wcam, 533.0, 112.5, 24.0);
            verifyBerthReachable(env, &comp_set.scene, &wcam, "board_dreadnaught_slot_8", 16.0);

            // Cross South Skybridge back to Central South Promenade -> Berths 06 & 05
            _ = walkToward(&wcam, 557.0, 110.0, 8.0);
            _ = walkToward(&wcam, 557.0, 0.0, 22.0);
            _ = walkToward(&wcam, 510.0, 0.0, 10.0);
            _ = walkToward(&wcam, 510.0, 21.0, 6.0);
            _ = walkToward(&wcam, 533.0, 22.5, 8.0);
            verifyBerthReachable(env, &comp_set.scene, &wcam, "board_dreadnaught_slot_6", 16.0);
            _ = walkToward(&wcam, 383.0, 22.5, 24.0);
            verifyBerthReachable(env, &comp_set.scene, &wcam, "board_dreadnaught_slot_5", 16.0);

            // Walk out onto L1 East Rim Observation Pier (x = 684) through x = 600 portal archway!
            _ = walkToward(&wcam, 402.0, 20.0, 6.0);
            _ = walkToward(&wcam, 402.0, -10.0, 8.0);
            _ = walkToward(&wcam, 580.0, -10.0, 28.0);
            _ = walkToward(&wcam, 580.0, 0.0, 5.0);
            check(env, walkToward(&wcam, 682.0, 0.0, 20.0) and @abs(wcam.seated_ctrl.floor_y - 16.0) < 0.35, "walked through x=600 archway onto East Rim Observation Pier (x={d:.1})", .{wcam.cur_pose.pos.x});

            // Return to Central Spine Escalator -> ascend to Upper Deck U2 (y = 62.0m)!
            _ = walkToward(&wcam, 580.0, 0.0, 20.0);
            _ = walkToward(&wcam, 580.0, -10.0, 5.0);
            _ = walkToward(&wcam, 404.0, -10.0, 28.0);
            _ = walkToward(&wcam, 404.0, 12.0, 6.0);
            check(env, walkToward(&wcam, 509.0, 12.0, 20.0) and @abs(wcam.seated_ctrl.floor_y - 62.0) < 0.4, "climbed Central Escalator to Upper Heavy Deck U2 (floor_y={d:.2})", .{wcam.seated_ctrl.floor_y});

            // Visit ALL 8 Upper Deck Cartridge Berths (09..16) + U2 Skybridge + Master Control Tower!
            _ = walkToward(&wcam, 509.0, 21.0, 5.0);
            _ = walkToward(&wcam, 533.0, 22.5, 8.0);
            verifyBerthReachable(env, &comp_set.scene, &wcam, "board_dreadnaught_u2", 62.0);
            _ = walkToward(&wcam, 383.0, 22.5, 24.0);
            verifyBerthReachable(env, &comp_set.scene, &wcam, "board_dreadnaught_slot_13", 62.0);

            _ = walkToward(&wcam, 338.0, 21.0, 10.0);
            _ = walkToward(&wcam, 338.0, 110.0, 18.0);
            _ = walkToward(&wcam, 383.0, 112.5, 10.0);
            verifyBerthReachable(env, &comp_set.scene, &wcam, "board_dreadnaught_slot_15", 62.0);
            _ = walkToward(&wcam, 533.0, 112.5, 24.0);
            verifyBerthReachable(env, &comp_set.scene, &wcam, "board_dreadnaught_slot_16", 62.0);

            // Cross U2 High-Clearance East Skybridge (y = 81.5m) straight across to U2 North Pier -> Berths 10 & 09
            _ = walkToward(&wcam, 557.0, 110.0, 8.0);
            check(env, walkToward(&wcam, 557.0, 0.0, 22.0) and @abs(wcam.seated_ctrl.floor_y - 81.5) < 0.4, "crossed U2 High-Clearance East Skybridge (floor_y={d:.2})", .{wcam.seated_ctrl.floor_y});
            _ = walkToward(&wcam, 557.0, -110.0, 22.0);
            _ = walkToward(&wcam, 533.0, -112.5, 8.0);
            verifyBerthReachable(env, &comp_set.scene, &wcam, "board_dreadnaught_slot_10", 62.0);
            _ = walkToward(&wcam, 383.0, -112.5, 24.0);
            verifyBerthReachable(env, &comp_set.scene, &wcam, "board_dreadnaught_slot_9", 62.0);

            // Cross U2 West Sky-Concourse to U2 Central North Promenade -> Berths 11 & 12 -> Control Tower (y = 66.0m)!
            _ = walkToward(&wcam, 338.0, -110.0, 10.0);
            _ = walkToward(&wcam, 338.0, -21.0, 18.0);
            _ = walkToward(&wcam, 383.0, -22.5, 10.0);
            verifyBerthReachable(env, &comp_set.scene, &wcam, "board_dreadnaught_slot_11", 62.0);
            _ = walkToward(&wcam, 533.0, -22.5, 24.0);
            verifyBerthReachable(env, &comp_set.scene, &wcam, "board_dreadnaught_slot_12", 62.0);

            _ = walkToward(&wcam, 568.0, -20.0, 8.0);
            _ = walkToward(&wcam, 568.0, 0.0, 6.0);
            check(env, walkToward(&wcam, 601.0, 0.0, 10.0) and @abs(wcam.seated_ctrl.floor_y - 66.0) < 0.35, "climbed into panoramic Master Control Tower (floor_y={d:.2})", .{wcam.seated_ctrl.floor_y});
        }

        var cam = Camera{};
        cam.setFromSpec(comp_set.scene.camera, true);
        cam.active_mode = .fly;

        // Shot 92: Inside the Double-Decker 16-Dreadnaught Megawarehouse showing both decks, concourses, cranes & ships!
        sp_state = .{};
        sp_state.publishRuntime(&state);
        cam.cur_pose = @TypeOf(cam.cur_pose).fromLookAt(m.Vec3.init(334.0, 38.0, -32.0), m.Vec3.init(518.0, 28.0, 18.0), 68.0);
        cam.goal_pose = cam.cur_pose;
        try lift.shot(env, "92_spaceport_16_dreadnaughts_interior", &comp_set.scene, &comp_set.compiled, &cam, &state, 8.0, null, 0.02);

        // Shot 96: Close-up catwalk & telescoping boarding jetbridge docked to Berth 04 (TNS Vanguard)!
        cam.cur_pose = @TypeOf(cam.cur_pose).fromLookAt(m.Vec3.init(514.0, 18.4, -14.0), m.Vec3.init(542.0, 17.6, -38.0), 64.0);
        cam.goal_pose = cam.cur_pose;
        try lift.shot(env, "96_spaceport_catwalk_jetbridge_berth", &comp_set.scene, &comp_set.compiled, &cam, &state, 8.3, null, 0.02);

        // Shot 93: Exterior East-Rim Cantilevered Docks — Refined 112m Dreadnaught held over open space by Robotic Grapple Arms!
        try state.setRuntime("sp_ship_5_x", 668.0, true);
        try state.setRuntime("sp_slot_6_present", 0.0, true);
        try state.setRuntime("sp_ai_x", 153.0, true);
        try state.setRuntime("sp_ai_clamp", 1.0, true);
        try state.setRuntime("sp_arm_clamp_2", 1.0, true);
        try state.setRuntime("sp_ai_thrust", 0.85, true);
        try state.setRuntime("sp_arm_clamp", 1.0, true);
        try state.setRuntime("sp_arm_reach", 1.0, true);
        try state.setRuntime("sp_arm_defend", 0.0, true);
        try state.setRuntime("sp_barricade", 0.0, true);
        try state.setRuntime("sp_alert", 0.0, true);
        cam.cur_pose = @TypeOf(cam.cur_pose).fromLookAt(m.Vec3.init(758.0, 34.0, -6.0), m.Vec3.init(688.0, 14.0, 45.0), 62.0);
        cam.goal_pose = cam.cur_pose;
        try lift.shot(env, "93_spaceport_edge_robotic_arms", &comp_set.scene, &comp_set.compiled, &cam, &state, 8.6, null, 0.015);

        // Shot 94: Crash-Suspected Barricade Lockdown — Blast Shutters, Crimson Repulsor Shield & Crossed Defense Arms!
        try state.setRuntime("sp_ship_5_x", 515.0, true);
        try state.setRuntime("sp_slot_6_present", 1.0, true);
        try state.setRuntime("sp_ai_x", 0.0, true);
        try state.setRuntime("sp_arm_clamp_2", 0.0, true);
        try state.setRuntime("sp_arm_clamp", 0.0, true);
        try state.setRuntime("sp_arm_defend", 1.0, true);
        try state.setRuntime("sp_barricade", 1.0, true);
        try state.setRuntime("sp_alert", 1.0, true);
        cam.cur_pose = @TypeOf(cam.cur_pose).fromLookAt(m.Vec3.init(742.0, 36.0, 12.0), m.Vec3.init(608.0, 28.0, -28.0), 62.0);
        cam.goal_pose = cam.cur_pose;
        try lift.shot(env, "94_spaceport_crash_barricade_lockdown", &comp_set.scene, &comp_set.compiled, &cam, &state, 9.2, null, 0.015);

        // Shot 97: Returning Dreadnaught backing into highlighted Bay 02 (L1-B) with live wide-angle Rear Backup Camera PiP + visible reverse thrusters!
        try state.setRuntime("sp_arm_defend", 0.0, true);
        try state.setRuntime("sp_barricade", 0.0, true);
        try state.setRuntime("sp_alert", 0.0, true);
        try state.setRuntime("sp_arm_held", 0.0, true);
        try state.setRuntime("sp_return_active", 1.0, true);
        try state.setRuntime("sp_assign_dock_1", 1.0, true);
        try state.setRuntime("sp_arm_reach_1", 0.72, true);
        try state.setRuntime("skiff_throttle", -0.35, true);
        try state.setRuntime("skiff_retro_jet", 1.0, true);
        try state.setRuntime("skiff_reverse", 1.0, true);
        try state.setRuntime("skiff_third_person", 0.0, true);
        {
            const hull_eye = m.Vec3.init(768.0, 18.8, -45.0);
            const hull_fwd = m.Vec3.init(1.0, 0.0, 0.0);
            const hull_right = m.Vec3.init(0.0, 0.0, 1.0);
            const hull_up = m.Vec3.init(0.0, 1.0, 0.0);
            const mount = lib.avatar.craftMount(hull_eye, spaceport.DREAD_SEAT_EYE_LOCAL, hull_right, hull_up, hull_fwd);

            var pit_frame = lib.evaluator.FrameState.init(gpa);
            defer pit_frame.deinit();
            const main_cam = lib.CameraBasis{
                .pos = hull_eye,
                .right = hull_right,
                .up = hull_up,
                .fwd = hull_fwd.add(m.Vec3.init(0.0, -0.14, 0.0)).normalize(),
                .fov_deg = 62.0,
                .fov_tan = @tan(std.math.degreesToRadians(62.0) * 0.5),
                .near = 0.06,
                .far = 4000.0,
            };
            try env.frame.evaluateWithState(&comp_set.scene, &comp_set.compiled, env.atlas, main_cam, 9.6, &state);
            try pit_frame.evaluateWithState(&dread_sc, &dread_comp, env.atlas, main_cam, 9.6, &state);
            for (pit_frame.node_gpus.items) |*node| {
                const local = m.Mat4{ .cols = .{ node.col0, node.col1, node.col2, node.col3 } };
                node.* = lib.evaluator.NodeGpu.fromMat4(mount.mul(local));
            }
            const b_pos4 = mount.mulVec4(m.Vec4.init(0.0, 18.2, 6.8, 1.0));
            const pitch_rad = std.math.degreesToRadians(-8.0);
            const b_fwd = hull_fwd.scale(-@cos(pitch_rad)).add(hull_up.scale(@sin(pitch_rad))).normalize();
            const b_right = b_fwd.cross(hull_up).normalize();
            const b_up = b_right.cross(b_fwd).normalize();
            const bcam = lib.CameraBasis{
                .pos = m.Vec3.init(b_pos4.x, b_pos4.y, b_pos4.z),
                .right = b_right,
                .up = b_up,
                .fwd = b_fwd,
                .fov_deg = 108.0,
                .fov_tan = @tan(std.math.degreesToRadians(108.0) * 0.5),
                .near = 0.35,
                .far = 4000.0,
            };
            const lw: f32 = @floatFromInt(env.w);
            const lh: f32 = @floatFromInt(env.h);
            const pip_w = lw * 0.40;
            const pip_h = pip_w * 0.58;
            const pip_x = (lw - pip_w) * 0.5;
            const pip_y: f32 = 16.0;
            env.ui.beginFrame(lw, lh);
            env.ui.dl.roundedRect(.{ .x = pip_x, .y = pip_y, .w = pip_w, .h = pip_h }, m.Vec4.init(0, 0, 0, 0), 4.0, m.Vec4.init(0.22, 0.96, 0.56, 0.95), 2.5, 0);
            env.ui.endFrame();
            env.renderer.render(
                lib.bench.df_headless_fbo(env.hctx),
                env.w,
                env.h,
                lw,
                lh,
                main_cam,
                &comp_set.scene.environment,
                env.frame,
                .{
                    .pit_nodes = pit_frame.node_gpus.items,
                    .pit_mats = pit_frame.mat_gpus.items,
                    .pit_use_dread = true,
                    .backup_cam = .{
                        .cam = bcam,
                        .rect_x = pip_x,
                        .rect_y = pip_y,
                        .rect_w = pip_w,
                        .rect_h = pip_h,
                    },
                },
                9.6,
                env.ui.dl.prims.items,
            );
            lib.bench.df_headless_gl_finish();
            var luma: f32 = 0.0;
            const ok_png = lib.bench.df_headless_save_png(env.hctx, "tests/out/97_dreadnaught_backup_cam_return.png", &luma);
            check(env, ok_png and luma >= 0.015, "saved 97_dreadnaught_backup_cam_return.png (luma={d:.3}) with live wide-angle rear backup cam & reverse thrusters", .{luma});
        }
        try state.setRuntime("sp_return_active", 0.0, true);
        try state.setRuntime("sp_assign_dock_1", 0.0, true);
        try state.setRuntime("sp_arm_reach_1", 0.0, true);
        try state.setRuntime("skiff_retro_jet", 0.0, true);
        try state.setRuntime("skiff_reverse", 0.0, true);
    }

    // Shot 95: Pilotable 112m Dreadnaught Command Bridge overlooking forward armored bow & railguns (with Assigned Bay 02 readout)!
    if (env.renderer.uploadWorkspaceMesh(dread_comp.vertices, dread_comp.indices)) {
        try state.setRuntime("sp_alert", 0.0, true);
        try state.setRuntime("sp_barricade", 0.0, true);
        try state.setRuntime("sp_arm_held", 0.0, true);
        try state.setRuntime("sp_return_active", 1.0, true);
        try state.setRuntime("sp_assign_dock_1", 1.0, true);
        try state.setRuntime("skiff_third_person", 0.0, true);
        try state.setRuntime("skiff_throttle", -0.35, true);
        try state.setRuntime("skiff_retro_jet", 1.0, true);
        try state.setRuntime("skiff_speed_norm", 0.25, true);
        var dcam = Camera{};
        dcam.setFromSpec(dread_sc.camera, true);
        try lift.shot(env, "95_dreadnaught_command_bridge", &dread_sc, &dread_comp, &dcam, &state, 3.5, null, 0.02);

        // Shot 98: Close-up looking directly into the hollow quad fusion bells, central meganozzle & 32 perimeter micro-nozzles!
        try state.setRuntime("skiff_throttle", 0.0, true);
        try state.setRuntime("skiff_main_jet", 0.18, true);
        try state.setRuntime("skiff_retro_jet", 0.0, true);
        dcam.active_mode = .fly;
        dcam.cur_pose = @TypeOf(dcam.cur_pose).fromLookAt(m.Vec3.init(5.2, 8.2, 31.5), m.Vec3.init(3.2, 6.4, 18.0), 54.0);
        dcam.goal_pose = dcam.cur_pose;
        try lift.shot(env, "98_dreadnaught_engine_nozzles", &dread_sc, &dread_comp, &dcam, &state, 4.0, null, 0.015);
    }

    // 9. Emergency Fuel Drone delivery cutscene off the normal Quincy port of entry!
    {
        var skiff_sc = try lift.loadScene(env, "workspaces/skiff_cockpit.dfs");
        defer skiff_sc.deinit();
        var skiff_comp = try lib.evaluator.compileWorkspace(gpa, &skiff_sc);
        defer skiff_comp.deinit();
        var drone_sc = try lift.loadScene(env, "workspaces/fuel_drone.dfs");
        defer drone_sc.deinit();
        var drone_comp = try lib.evaluator.compileWorkspace(gpa, &drone_sc);
        defer drone_comp.deinit();

        check(env, env.renderer.uploadPitMesh(skiff_comp.vertices, skiff_comp.indices), "upload skiff mesh for drone cutscene", .{});
        check(env, env.renderer.uploadDroneMesh(drone_comp.vertices, drone_comp.indices), "upload fuel_drone.dfs mesh", .{});

        if (links.composite) |*comp_set| {
            check(env, env.renderer.uploadWorkspaceMesh(comp_set.compiled.vertices, comp_set.compiled.indices), "restore quincy composite mesh for drone shots", .{});

            // Simulate landing off-apron on Quincy with 0% fuel and paying via Bank app.
            try state.setEx(vehicle.FUEL_VAR, 0.0, true);
            try state.setEx(vehicle.CREDITS_VAR, 120.0, true);
            const charge = vehicle.chargeEmergencyFuelDrone(&state, .emergency_reserve);
            check(env, charge != null, "Bank emergency fuel drone charge succeeds at 0% fuel", .{});

            const off_apron_mount = lib.avatar.cockpitMatrix(
                m.Vec3.init(96.0, 0.0, -28.0),
                m.Vec3.init(1.0, 0.0, 0.0),
                m.Vec3.init(0.0, 1.0, 0.0),
                m.Vec3.init(0.0, 0.0, -1.0),
            );
            var cs = lib.fuel_drone.FuelDroneCutscene{};
            cs.start(off_apron_mount, 0.0, 0.35, 45.0, true);

            var pit_frame = lib.evaluator.FrameState.init(gpa);
            defer pit_frame.deinit();
            var drone_frame = lib.evaluator.FrameState.init(gpa);
            defer drone_frame.deinit();

            const lw: f32 = @floatFromInt(env.w);
            const lh: f32 = @floatFromInt(env.h);

            // Shot 99: Exterior close-up at t=5.3s — hose locked to port intake with glowing cyan deuterium pulses flowing!
            _ = cs.step(5.3);
            const ap_ext = cs.animParams();
            try state.setEx(vehicle.FUEL_VAR, cs.current_fuel, true);
            try state.setRuntime("skiff_cutscene_hide", 1.0, true);
            try state.setRuntime("skiff_cabin_hide", 0.0, true);
            try state.setRuntime("drone_refuel_active", 1.0, true);
            try state.setRuntime("drone_thruster", ap_ext.thruster, true);
            try state.setRuntime("drone_hose_ext", ap_ext.hose_ext, true);
            try state.setRuntime("drone_clamp_lock", ap_ext.clamp_lock, true);
            try state.setRuntime("drone_flow", ap_ext.flow, true);
            try state.setRuntime("drone_flow_phase", ap_ext.flow_phase, true);
            try state.setRuntime("drone_tank_level", ap_ext.tank_level, true);
            try state.setRuntime("drone_done", ap_ext.done, true);

            const cam_ext = cs.cameraBasis(4000.0);
            try env.frame.evaluateWithState(&comp_set.scene, &comp_set.compiled, env.atlas, cam_ext, 5.3, &state);
            try state.setRuntime("skiff_cabin_hide", 1.0, true);
            try state.setRuntime("skiff_third_person", 1.0, true);
            try pit_frame.evaluateWithState(&skiff_sc, &skiff_comp, env.atlas, cam_ext, 5.3, &state);
            for (pit_frame.node_gpus.items) |*node| {
                const local = m.Mat4{ .cols = .{ node.col0, node.col1, node.col2, node.col3 } };
                node.* = lib.evaluator.NodeGpu.fromMat4(cs.skiff_mount.mul(local));
            }
            try drone_frame.evaluateWithState(&drone_sc, &drone_comp, env.atlas, cam_ext, 5.3, &state);
            const dm_ext = cs.droneWorldMount();
            for (drone_frame.node_gpus.items) |*node| {
                const local = m.Mat4{ .cols = .{ node.col0, node.col1, node.col2, node.col3 } };
                node.* = lib.evaluator.NodeGpu.fromMat4(dm_ext.mul(local));
            }
            env.renderer.render(
                lib.bench.df_headless_fbo(env.hctx),
                env.w,
                env.h,
                lw,
                lh,
                cam_ext,
                &comp_set.scene.environment,
                env.frame,
                .{
                    .pit_nodes = pit_frame.node_gpus.items,
                    .pit_mats = pit_frame.mat_gpus.items,
                    .pit_use_dread = false,
                    .drone_nodes = drone_frame.node_gpus.items,
                    .drone_mats = drone_frame.mat_gpus.items,
                },
                5.3,
                &.{},
            );
            lib.bench.df_headless_gl_finish();
            var luma_ext: f32 = 0.0;
            const ok_ext = lib.bench.df_headless_save_png(env.hctx, "tests/out/99_quincy_fuel_drone_connect.png", &luma_ext);
            check(env, ok_ext and luma_ext >= 0.015, "saved 99_quincy_fuel_drone_connect.png (luma={d:.3})", .{luma_ext});

            // Shot 100: Cockpit fuel gauge close-up at t=7.4s — FUEL needle rising while drone pumps outside port canopy!
            _ = cs.step(2.1);
            const ap_pit = cs.animParams();
            check(env, cs.current_fuel > 0.15 and ap_pit.cockpit_shot, "cutscene cockpit shot active while fuel climbs (fuel={d:.2})", .{cs.current_fuel});
            try state.setEx(vehicle.FUEL_VAR, cs.current_fuel, true);
            try state.setRuntime("skiff_cabin_hide", 0.0, true);
            try state.setRuntime("drone_thruster", ap_pit.thruster, true);
            try state.setRuntime("drone_hose_ext", ap_pit.hose_ext, true);
            try state.setRuntime("drone_clamp_lock", ap_pit.clamp_lock, true);
            try state.setRuntime("drone_flow", ap_pit.flow, true);
            try state.setRuntime("drone_flow_phase", ap_pit.flow_phase, true);
            try state.setRuntime("drone_tank_level", ap_pit.tank_level, true);
            try state.setRuntime("drone_done", ap_pit.done, true);

            const cam_pit = cs.cameraBasis(4000.0);
            try env.frame.evaluateWithState(&comp_set.scene, &comp_set.compiled, env.atlas, cam_pit, 7.4, &state);
            try state.setRuntime("skiff_cabin_hide", 1.0, true);
            try state.setRuntime("skiff_third_person", 0.0, true);
            try pit_frame.evaluateWithState(&skiff_sc, &skiff_comp, env.atlas, cam_pit, 7.4, &state);
            for (pit_frame.node_gpus.items) |*node| {
                const local = m.Mat4{ .cols = .{ node.col0, node.col1, node.col2, node.col3 } };
                node.* = lib.evaluator.NodeGpu.fromMat4(cs.skiff_mount.mul(local));
            }
            try drone_frame.evaluateWithState(&drone_sc, &drone_comp, env.atlas, cam_pit, 7.4, &state);
            const dm_pit = cs.droneWorldMount();
            for (drone_frame.node_gpus.items) |*node| {
                const local = m.Mat4{ .cols = .{ node.col0, node.col1, node.col2, node.col3 } };
                node.* = lib.evaluator.NodeGpu.fromMat4(dm_pit.mul(local));
            }
            env.renderer.render(
                lib.bench.df_headless_fbo(env.hctx),
                env.w,
                env.h,
                lw,
                lh,
                cam_pit,
                &comp_set.scene.environment,
                env.frame,
                .{
                    .pit_nodes = pit_frame.node_gpus.items,
                    .pit_mats = pit_frame.mat_gpus.items,
                    .pit_use_dread = false,
                    .drone_nodes = drone_frame.node_gpus.items,
                    .drone_mats = drone_frame.mat_gpus.items,
                },
                7.4,
                &.{},
            );
            lib.bench.df_headless_gl_finish();
            var luma_pit: f32 = 0.0;
            const ok_pit = lib.bench.df_headless_save_png(env.hctx, "tests/out/100_quincy_fuel_drone_gauge.png", &luma_pit);
            check(env, ok_pit and luma_pit >= 0.015, "saved 100_quincy_fuel_drone_gauge.png (luma={d:.3})", .{luma_pit});

            try state.setRuntime("skiff_cutscene_hide", 0.0, true);
            try state.setRuntime("drone_refuel_active", 0.0, true);
        }
    }

    check(env, vehicle.buyFuelPack(&state, 0.25, 35.0), "can buy 25% fuel", .{});
    vehicle.setClearance(&state, true);
    check(env, vehicle.hasClearance(&state), "clearance granted", .{});

    var med = try lift.loadScene(env, "workspaces/quincy_lod_med.dfs");
    defer med.deinit();
    var med_comp = try lib.evaluator.compileWorkspace(gpa, &med);
    defer med_comp.deinit();

    var far = try lift.loadScene(env, "workspaces/quincy_lod_far.dfs");
    defer far.deinit();
    check(env, far.remotes.len == 0, "far lod is a prop scene", .{});

    var corridor = try lift.loadScene(env, "workspaces/corridor.dfs");
    defer corridor.deinit();
    check(env, corridor.remotes.len >= 1, "corridor declares quincy remote", .{});
}

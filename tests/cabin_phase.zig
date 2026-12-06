//! Smoke phase: CABIN B-02 add-on link (Door B-02 in Deck B // Sector Corridor).
//!
//! Exercises, headlessly: sealed door -> summon -> staged load -> stitch -> door slides open -> walk in,
//! walk out again (the cabin stays connected) -> top-open refrigerator lid, hotplate, fold-down sink
//! cover (lift, water on/off, low/high flow, fill + overflow drain), bathroom sliding door, light
//! switch -> the cabin loaded standalone.

const std = @import("std");
const lib = @import("space_lib");
const lift = @import("lift_phase.zig");
const m = lib.math;
const Camera = lib.Camera;
const evaluator = lib.evaluator;
const protocol_mod = lib.protocol;
const addon = lib.addon;

const Env = lift.Env;
const check = lift.check;
const shot = lift.shot;
const placeCamera = lift.placeCamera;
const lookTo = lift.lookTo;
const walkAhead = lift.walkAhead;

fn findNode(comp: *const evaluator.CompiledWorkspace, name: []const u8) ?usize {
    for (comp.runtime_nodes, 0..) |rn, i| {
        if (std.mem.eql(u8, rn.node.name, name)) return i;
    }
    return null;
}

/// Host-frame position of a cabin-local floor point (cabin mount: origin (-1.72, 0, -3.35), yaw +90).
fn cabinPos(local_x: f32, local_z: f32) [2]f32 {
    return .{ -1.72 + local_z, -3.35 - local_x };
}

/// Press a control the way the app does (activate + step the state store so the animation settles).
fn press(env: Env, sc: *const lib.model.Scene, state: *lib.state.StateStore, name: []const u8) !void {
    const ci = sc.findControlIdx(name) orelse {
        check(env, false, "control '{s}' exists", .{name});
        return;
    };
    const eff = try protocol_mod.activateControl(sc, ci, state);
    check(env, eff == .activated_tech, "pressing '{s}' operates it", .{name});
    for (0..14) |_| state.step(0.05);
}

pub fn run(env: Env) !void {
    const gpa = env.gpa;

    // ---------------------------------------------------------------- corridor host
    var host = try lift.loadScene(env, "workspaces/corridor.dfs");
    defer host.deinit();
    var host_comp = try evaluator.compileWorkspace(gpa, &host);
    defer host_comp.deinit();
    if (!env.renderer.uploadWorkspaceMesh(host_comp.vertices, host_comp.indices)) return error.UploadFailed;

    var state = lib.state.StateStore.init(gpa);
    defer state.deinit();
    var links = addon.LinkSet.init(gpa);
    defer links.deinit();
    links.reset(env.io, &host, "workspaces/corridor.dfs", &state);

    // cabin + quincy distant remote
    check(env, links.links.items.len == 2, "corridor declares cabin + quincy remote (got {d})", .{links.links.items.len});
    check(env, !state.isSatisfied("cabin_b02_offline"), "cabin scene file is present (link is connected)", .{});
    check(env, host.findControlIdx("summon_cabin_b02") != null, "corridor has the Door B-02 summon control", .{});
    check(env, host.lights.len <= 8, "corridor light budget leaves room for the cabin ({d} lights)", .{host.lights.len});

    // ---------------------------------------------------------------- 46: door sealed + hovering the pad
    var cam = Camera{};
    placeCamera(&cam, &host, 0.20, -3.35, 90.0, -2.0);
    try shot(env, "46_cabin_door_closed", &host, &host_comp, &cam, &state, 1.5, "summon_cabin_b02", 0.04);

    {
        var wc = Camera{};
        placeCamera(&wc, &host, -0.30, -3.35, 90.0, 0.0);
        var t: f32 = 0;
        while (t < 3.0) : (t += 0.05) wc.update(&.{ .move_fwd = 1.0, .viewport_h = 800 }, 0.05);
        check(env, wc.cur_pose.pos.x > -1.65, "closed door: corridor wall stops the player (x={d:.2})", .{wc.cur_pose.pos.x});
    }

    // ---------------------------------------------------------------- summon -> staged load
    const ctrl_idx = host.findControlIdx("summon_cabin_b02").?;
    const eff = try protocol_mod.activateControl(&host, ctrl_idx, &state);
    check(env, eff == .summon_link, "pressing the door pad yields a summon effect", .{});
    check(env, links.summon("cabin_b02", &state) == .started, "summon starts the load stage", .{});

    var t: f32 = 1.5;
    var shot_mid = false;
    var stitched = false;
    var frames: usize = 0;
    while (frames < 400 and !stitched) : (frames += 1) {
        const dt: f32 = 0.05;
        t += dt;
        state.step(dt);
        const res = links.step(env.io, dt, &host, &host_comp, &state);
        if (!shot_mid and state.get("cabin_b02_progress") > 0.5 and links.stageOf("cabin_b02").? == .loading) {
            shot_mid = true;
            try shot(env, "47_cabin_door_loading", &host, &host_comp, &cam, &state, t, null, 0.04);
        }
        if (res.stitched) stitched = true;
    }
    check(env, stitched and shot_mid, "cabin loaded and stitched ({d} frames)", .{frames});
    const comp_ptr = &links.composite.?;
    const csc = &comp_ptr.scene;
    protocol_mod.seedSceneDefaults(csc, &state) catch {};
    check(env, comp_ptr.scene.lights.len <= evaluator.MAX_POINT_LIGHTS, "composite lights fit the renderer ({d} <= {d})", .{ csc.lights.len, evaluator.MAX_POINT_LIGHTS });
    check(env, csc.lights.len == host.lights.len + 4, "cabin brings 4 lights (composite has {d})", .{csc.lights.len});
    check(env, csc.controls.len == host.controls.len + 10, "cabin brings door, fridge, hotplate, sink, two light switches and bath-door controls ({d} total)", .{csc.controls.len});
    std.debug.print("lift: cabin composite nodes={d} verts={d} mats={d}\n", .{ comp_ptr.compiled.runtime_nodes.len, comp_ptr.compiled.vertices.len, csc.materials.len });
    if (!env.renderer.uploadWorkspaceMesh(comp_ptr.compiled.vertices, comp_ptr.compiled.indices)) return error.UploadFailed;

    var rects: [lib.MAX_EXTRA_BOUNDS]lib.WalkBounds = undefined;
    check(env, links.walkRects(&state, &rects) == 0, "floor stays closed while the door is still sliding", .{});
    for (0..14) |_| {
        t += 0.05;
        state.step(0.05);
        _ = links.step(env.io, 0.05, &host, &host_comp, &state);
    }
    const n_rects = links.walkRects(&state, &rects);
    check(env, n_rects == 7, "door open: doorway lane + cabin aisle + 5 extra areas (incl. shower) walkable (n={d})", .{n_rects});

    // ---------------------------------------------------------------- 48: open door from the corridor
    placeCamera(&cam, &host, 0.10, -3.35, 90.0, -2.0);
    cam.setExtraBounds(rects[0..n_rects]);
    try shot(env, "48_cabin_door_open", csc, &comp_ptr.compiled, &cam, &state, t, "summon_cabin_b02", 0.04);

    // ---------------------------------------------------------------- walk in, and out again, at will
    {
        var wc = Camera{};
        placeCamera(&wc, &host, -0.30, -3.35, 90.0, 0.0);
        wc.setExtraBounds(rects[0..n_rects]);
        var tt: f32 = 0;
        while (tt < 1.6) : (tt += 0.05) wc.update(&.{ .move_fwd = 1.0, .viewport_h = 800 }, 0.05);
        const x_in = wc.cur_pose.pos.x;
        check(env, x_in < -2.6, "walked from the corridor into the cabin (x={d:.2})", .{x_in});
        // turn around and walk back out
        wc.seated_ctrl.yaw = std.math.degreesToRadians(-90.0);
        wc.goal_pose = wc.seated_ctrl.currentPose();
        wc.cur_pose = wc.goal_pose;
        tt = 0;
        while (tt < 3.0) : (tt += 0.05) wc.update(&.{ .move_fwd = 1.0, .viewport_h = 800 }, 0.05);
        const x_out = wc.cur_pose.pos.x;
        check(env, x_out > 0.5, "walked back out into the corridor (x={d:.2})", .{x_out});
        // and in again: still connected
        wc.seated_ctrl.yaw = std.math.degreesToRadians(90.0);
        wc.goal_pose = wc.seated_ctrl.currentPose();
        wc.cur_pose = wc.goal_pose;
        tt = 0;
        while (tt < 2.2) : (tt += 0.05) wc.update(&.{ .move_fwd = 1.0, .viewport_h = 800 }, 0.05);
        check(env, wc.cur_pose.pos.x < -2.6, "…and back in again (x={d:.2})", .{wc.cur_pose.pos.x});
        // can't squeeze sideways into the furniture-lined walls near the entry: entry area is bounded in z
        var sc2 = Camera{};
        const p = cabinPos(0.0, -1.0);
        placeCamera(&sc2, &host, p[0], p[1], 90.0, 0.0);
        sc2.setExtraBounds(rects[0..n_rects]);
        tt = 0;
        while (tt < 2.0) : (tt += 0.05) sc2.update(&.{ .move_right = -1.0, .viewport_h = 800 }, 0.05); // local +X (toward the kitchen)
        check(env, sc2.cur_pose.pos.z > -3.35 - 0.62, "aisle keeps you out of the kitchen counter (z={d:.2})", .{sc2.cur_pose.pos.z});
    }

    // ---------------------------------------------------------------- interior: micro-kitchen + refrigerator
    const lid_idx = findNode(&comp_ptr.compiled, "fridge_lid") orelse return error.MissingLid;
    const lid_probe = m.Vec3.init(-0.31, 0.025, 0.0);

    var p = cabinPos(-0.10, -1.70);
    placeCamera(&cam, &host, p[0], p[1], 0.0, -20.0);
    cam.setExtraBounds(rects[0..n_rects]);
    try shot(env, "49_cabin_kitchen_fridge_closed", csc, &comp_ptr.compiled, &cam, &state, t + 1.0, "cabin_fridge", 0.04);
    const lid_closed_y = env.frame.world_mats.items[lid_idx].transformPoint(lid_probe).y;
    check(env, lid_closed_y > 0.85 and lid_closed_y < 0.95, "fridge lid closed sits on the cabinet top (y={d:.2})", .{lid_closed_y});

    try press(env, csc, &state, "cabin_fridge");
    check(env, state.isSatisfied("cabin_fridge_open"), "fridge toggle is persisted state (on)", .{});
    try shot(env, "50_cabin_fridge_open", csc, &comp_ptr.compiled, &cam, &state, t + 1.2, "cabin_fridge", 0.04);
    const lid_open_y = env.frame.world_mats.items[lid_idx].transformPoint(lid_probe).y;
    check(env, lid_open_y > 1.10, "fridge lid swings up when opened (y={d:.2})", .{lid_open_y});

    // closing it again returns the lid
    try press(env, csc, &state, "cabin_fridge");
    try env.frame.evaluateWithState(csc, &comp_ptr.compiled, env.atlas, cam.basis(), t + 1.4, &state);
    const lid_again_y = env.frame.world_mats.items[lid_idx].transformPoint(lid_probe).y;
    check(env, lid_again_y < 0.95, "fridge lid closes again (y={d:.2})", .{lid_again_y});
    try press(env, csc, &state, "cabin_fridge"); // leave it open for the screenshot below

    // Hotplate
    try press(env, csc, &state, "cabin_hotplate");
    try shot(env, "51_cabin_hotplate_on", csc, &comp_ptr.compiled, &cam, &state, t + 1.6, "cabin_hotplate", 0.04);

    // ---------------------------------------------------------------- fold-down sink cover
    p = cabinPos(-0.18, -3.25);
    placeCamera(&cam, &host, p[0], p[1], 0.0, -12.0);
    cam.setExtraBounds(rects[0..n_rects]);

    const cover_idx = findNode(&comp_ptr.compiled, "sink_cover") orelse return error.MissingSinkCover;
    const faucet_idx = findNode(&comp_ptr.compiled, "sink_faucet") orelse return error.MissingFaucet;
    const stream_idx = findNode(&comp_ptr.compiled, "sink_water_stream") orelse return error.MissingStream;
    const surface_idx = findNode(&comp_ptr.compiled, "sink_water_surface") orelse return error.MissingSinkSurface;
    const lid_edge = m.Vec3.init(-0.45, 0.0, 0.0);
    const spout_pt = m.Vec3.init(-0.165, 0.096, 0.0);
    const surface_pt = m.Vec3.init(0.0, 0.0, 0.0);

    try env.frame.evaluateWithState(csc, &comp_ptr.compiled, env.atlas, cam.basis(), t + 1.7, &state);
    const closed_tip_y = env.frame.world_mats.items[cover_idx].transformPoint(lid_edge).y;
    const stowed_spout_y = env.frame.world_mats.items[faucet_idx].transformPoint(spout_pt).y;
    const stowed_stream = env.frame.world_mats.items[stream_idx].cols[0].xyz().len();

    // The closed cover hides the faucet, so the water valve is locked and no stream is showing.
    try press(env, csc, &state, "cabin_sink_water");
    check(env, state.get("cabin_sink_water_on") < 0.5, "sink water stays off while the cover is closed", .{});
    check(env, stowed_stream < 0.01, "closed sink shows no stream ({d:.3})", .{stowed_stream});
    check(env, stowed_spout_y < 1.00, "closed sink stows the faucet under the lid (spout y={d:.3})", .{stowed_spout_y});

    try press(env, csc, &state, "cabin_sink_fold");
    check(env, state.isSatisfied("cabin_sink_unfolded"), "sink cover lifts", .{});
    try shot(env, "58_cabin_sink_open", csc, &comp_ptr.compiled, &cam, &state, t + 1.8, "cabin_sink_fold", 0.04);
    const open_tip_y = env.frame.world_mats.items[cover_idx].transformPoint(lid_edge).y;
    const raised_spout_y = env.frame.world_mats.items[faucet_idx].transformPoint(spout_pt).y;
    check(env, open_tip_y > closed_tip_y + 0.35, "sink cover swings up ({d:.2} -> {d:.2})", .{ closed_tip_y, open_tip_y });
    check(env, raised_spout_y > stowed_spout_y + 0.15 and raised_spout_y > 1.12, "telescoping faucet rises well above the basin rim ({d:.3} -> {d:.3})", .{ stowed_spout_y, raised_spout_y });

    // Water runs only once the cover is open; high flow widens the stream.
    try press(env, csc, &state, "cabin_sink_water");
    check(env, state.isSatisfied("cabin_sink_water_on"), "water runs once the cover is open", .{});
    for (0..40) |_| {
        state.step(0.05);
        try protocol_mod.stepSimulations(csc, &state, 0.05);
    }
    try env.frame.evaluateWithState(csc, &comp_ptr.compiled, env.atlas, cam.basis(), t + 2.0, &state);
    const low_level = state.get("cabin_sink_level");
    const low_stream = env.frame.world_mats.items[stream_idx].cols[0].xyz().len();
    const low_surface_y = env.frame.world_mats.items[surface_idx].transformPoint(surface_pt).y;
    check(env, low_level > 0.05, "low flow fills the basin ({d:.2})", .{low_level});
    check(env, low_stream > 0.01, "low flow shows a stream ({d:.3})", .{low_stream});
    check(env, low_surface_y > 0.892, "water surface rises with the level (y={d:.3})", .{low_surface_y});

    try press(env, csc, &state, "cabin_sink_flow");
    check(env, state.isSatisfied("cabin_sink_flow_high"), "flow switches to high", .{});
    try env.frame.evaluateWithState(csc, &comp_ptr.compiled, env.atlas, cam.basis(), t + 2.2, &state);
    const high_stream = env.frame.world_mats.items[stream_idx].cols[0].xyz().len();
    check(env, high_stream > low_stream + 0.05, "high flow is a fatter stream ({d:.2} -> {d:.2})", .{ low_stream, high_stream });

    // High flow fills faster and the overflow drain clamps the level below the rim.
    for (0..40) |_| {
        state.step(0.05);
        try protocol_mod.stepSimulations(csc, &state, 0.05);
    }
    const high_level = state.get("cabin_sink_level");
    check(env, high_level > low_level + 0.05, "high flow fills faster ({d:.2} -> {d:.2})", .{ low_level, high_level });
    for (0..2000) |_| try protocol_mod.stepSimulations(csc, &state, 0.05);
    try env.frame.evaluateWithState(csc, &comp_ptr.compiled, env.atlas, cam.basis(), t + 3.0, &state);
    const capped_level = state.get("cabin_sink_level");
    const capped_surface_y = env.frame.world_mats.items[surface_idx].transformPoint(surface_pt).y;
    check(env, capped_level <= 1.0001 and capped_level > 0.99, "overflow drain caps the basin level ({d:.3})", .{capped_level});
    check(env, capped_surface_y < 0.986, "basin never spills over the rim (surface {d:.3} < 0.986)", .{capped_surface_y});
    try shot(env, "60_cabin_sink_overflow", csc, &comp_ptr.compiled, &cam, &state, t + 3.0, "cabin_sink_flow", 0.04);

    // The cover won't close while the water is running; turn it off first, then lower it.
    try press(env, csc, &state, "cabin_sink_fold");
    check(env, state.isSatisfied("cabin_sink_unfolded"), "cover refuses to close while water is on", .{});
    try press(env, csc, &state, "cabin_sink_water");
    check(env, !state.isSatisfied("cabin_sink_water_on"), "water turns off", .{});
    try press(env, csc, &state, "cabin_sink_fold");
    check(env, !state.isSatisfied("cabin_sink_unfolded"), "sink cover lowers again", .{});

    // ---------------------------------------------------------------- bed + window, bathroom
    p = cabinPos(0.30, -3.00);
    placeCamera(&cam, &host, p[0], p[1], 180.0, -4.0);
    try shot(env, "52_cabin_bed_window", csc, &comp_ptr.compiled, &cam, &state, t + 1.8, null, 0.04);

    p = cabinPos(0.05, -3.75);
    placeCamera(&cam, &host, p[0], p[1], 90.0, -6.0);
    try shot(env, "53_cabin_bathroom_open", csc, &comp_ptr.compiled, &cam, &state, t + 2.0, "cabin_bath_door", 0.04);
    const door_idx = findNode(&comp_ptr.compiled, "bath_door") orelse return error.MissingDoor;
    const door_open_x = env.frame.world_mats.items[door_idx].transformPoint(m.Vec3.zero).z;
    try press(env, csc, &state, "cabin_bath_door");
    try shot(env, "54_cabin_bathroom_door_closed", csc, &comp_ptr.compiled, &cam, &state, t + 2.2, "cabin_bath_door", 0.04);
    const door_closed_x = env.frame.world_mats.items[door_idx].transformPoint(m.Vec3.zero).z;
    check(env, @abs(door_open_x - door_closed_x) > 0.6, "bathroom door slides ({d:.2} -> {d:.2})", .{ door_open_x, door_closed_x });
    try press(env, csc, &state, "cabin_bath_door"); // open it again

    // Walk into the bathroom through the doorway, then step into the walk-in shower stall
    {
        var wc = Camera{};
        const bp = cabinPos(0.0, -3.9);
        placeCamera(&wc, &host, bp[0], bp[1], 90.0, 0.0);
        wc.setExtraBounds(rects[0..n_rects]);
        var tt: f32 = 0;
        while (tt < 0.85) : (tt += 0.05) wc.update(&.{ .move_fwd = 1.0, .viewport_h = 800 }, 0.05);
        const local_z = wc.cur_pose.pos.x + 1.72;
        check(env, local_z < -5.0, "can walk through the doorway into the bathroom (local z={d:.2})", .{local_z});

        // Step right (cabin +X = world -Z, which is move_right = +1.0 when yaw = +90) through the shower entry gap,
        // then deeper into the stall (cabin -Z = world -X = move_fwd = +1.0)
        const sp = cabinPos(0.0, -5.08);
        placeCamera(&wc, &host, sp[0], sp[1], 90.0, 0.0);
        wc.setExtraBounds(rects[0..n_rects]);
        tt = 0;
        while (tt < 1.2) : (tt += 0.05) wc.update(&.{ .move_right = 1.0, .viewport_h = 800 }, 0.05); // cabin +X
        const shower_entry_x = -3.35 - wc.cur_pose.pos.z;
        check(env, shower_entry_x > 0.65, "player fits through the walk-in shower gap (local x={d:.2})", .{shower_entry_x});
        tt = 0;
        while (tt < 0.8) : (tt += 0.05) wc.update(&.{ .move_fwd = 1.0, .viewport_h = 800 }, 0.05); // cabin -Z
        const shower_stall_z = wc.cur_pose.pos.x + 1.72;
        check(env, shower_stall_z < -5.55, "player fits inside the shower stall under the head (local z={d:.2})", .{shower_stall_z});
    }

    // Inside-the-shower view (looking toward the showerhead & frosted screen)
    p = cabinPos(0.76, -5.72);
    placeCamera(&cam, &host, p[0], p[1], -140.0, 6.0);
    cam.setExtraBounds(rects[0..n_rects]);
    try shot(env, "62_cabin_inside_shower", csc, &comp_ptr.compiled, &cam, &state, t + 2.3, null, 0.04);

    // Two switchable forms of light:
    // 1) Overhead off, Bedside Mood Lamp still ON -> cozy amber evening glow
    try press(env, csc, &state, "cabin_light_switch");
    check(env, !state.isSatisfied("cabin_lights") and state.isSatisfied("cabin_bedside_lamp"), "overhead off while bedside mood lamp stays on", .{});
    p = cabinPos(0.18, -2.50);
    placeCamera(&cam, &host, p[0], p[1], 140.0, -8.0);
    cam.setExtraBounds(rects[0..n_rects]);
    try shot(env, "61_cabin_mood_lamp_only", csc, &comp_ptr.compiled, &cam, &state, t + 2.4, "cabin_bedside_lamp_switch", 0.03);

    // 2) Turn off the bedside mood lamp too -> both cabin lighting circuits off
    try press(env, csc, &state, "cabin_bedside_lamp_switch");
    check(env, !state.isSatisfied("cabin_bedside_lamp"), "bedside mood lamp switches off independently", .{});
    p = cabinPos(0.10, -1.2);
    placeCamera(&cam, &host, p[0], p[1], 0.0, -6.0);
    try shot(env, "55_cabin_lights_off", csc, &comp_ptr.compiled, &cam, &state, t + 2.5, null, 0.01);
    try press(env, csc, &state, "cabin_light_switch");
    try press(env, csc, &state, "cabin_bedside_lamp_switch");

    // Link runtime state isn't persisted; the fridge / hotplate / door toggles are
    {
        const saved = try lib.save.serializeStateAlloc(gpa, &state);
        defer gpa.free(saved);
        check(env, std.mem.indexOf(u8, saved, "cabin_b02") == null, "link runtime state stays out of save.zon", .{});
        check(env, std.mem.indexOf(u8, saved, "cabin_fridge_open") != null, "fridge state is saved", .{});
    }
    check(env, links.summon("cabin_b02", &state) == .ready, "summoning an open cabin again is a no-op", .{});

    // ---------------------------------------------------------------- standalone cabin
    var cabin = try lift.loadScene(env, "workspaces/cabin.dfs");
    defer cabin.deinit();
    var cabin_comp = try evaluator.compileWorkspace(gpa, &cabin);
    defer cabin_comp.deinit();
    if (!env.renderer.uploadWorkspaceMesh(cabin_comp.vertices, cabin_comp.indices)) return error.UploadFailed;
    var state2 = lib.state.StateStore.init(gpa);
    defer state2.deinit();
    std.debug.print("lift: cabin standalone nodes={d} verts={d} lights={d} controls={d}\n", .{ cabin_comp.runtime_nodes.len, cabin_comp.vertices.len, cabin.lights.len, cabin.controls.len });
    check(env, cabin.lights.len == 4, "cabin declares 4 lights", .{});
    check(env, cabin.walkable.len == 5, "cabin declares its furniture-shaped walkable areas (incl. shower)", .{});
    lib.protocol.seedSceneDefaults(&cabin, &state2) catch {};

    var cam2 = Camera{};
    cam2.setFromSpec(cabin.camera, true);
    cam2.cur_pose = cam2.goal_pose;
    try shot(env, "56_cabin_standalone_entry", &cabin, &cabin_comp, &cam2, &state2, 2.0, null, 0.04);
    placeCamera(&cam2, &cabin, 0.2, -5.0, 40.0, -10.0);
    try shot(env, "57_cabin_standalone_bathroom", &cabin, &cabin_comp, &cam2, &state2, 2.0, null, 0.04);
}

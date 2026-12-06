//! Smoke phase: LIFT B-NORTH add-on link.
//!
//! Exercises, headlessly: bulkhead lift bay (sealed) -> summon -> staged load -> stitch -> doors open ->
//! walk into the car (bounds only open after the doors do) -> deck selector panel (decks A/C/D rejected,
//! deck B "you are here") -> the lift scene loaded standalone.

const std = @import("std");
const lib = @import("space_lib");
const m = lib.math;
const Camera = lib.Camera;
const Renderer = lib.Renderer;
const FontAtlas = lib.FontAtlas;
const UiCtx = lib.UiCtx;
const dfs_parser = lib.dfs_parser;
const evaluator = lib.evaluator;
const transition_mod = lib.transition;
const protocol_mod = lib.protocol;
const addon = lib.addon;
const bench = lib.bench;

pub const Env = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    hctx: *bench.HeadlessCtx,
    renderer: *Renderer,
    atlas: *FontAtlas,
    ui: *UiCtx,
    frame: *evaluator.FrameState,
    failures: *usize,
    w: c_int,
    h: c_int,
};

pub fn check(env: Env, ok: bool, comptime fmt: []const u8, args: anytype) void {
    if (ok) {
        std.debug.print("lift: PASS " ++ fmt ++ "\n", args);
    } else {
        std.debug.print("lift: FAIL " ++ fmt ++ "\n", args);
        env.failures.* += 1;
    }
}

pub fn loadScene(env: Env, path: []const u8) !lib.model.Scene {
    const src = try std.Io.Dir.cwd().readFileAllocOptions(env.io, path, env.gpa, .limited(4 * 1024 * 1024), .of(u8), 0);
    defer env.gpa.free(src);
    var parsed = try dfs_parser.parseScene(env.gpa, src, path);
    switch (parsed) {
        .ok => |s| return s,
        .err => |*e| {
            defer e.deinit();
            std.debug.print("lift: parse error: {s}\n", .{e.diag.message});
            return error.ParseFailed;
        },
    }
}

pub fn shot(
    env: Env,
    name: []const u8,
    sc: *const lib.model.Scene,
    comp: *const evaluator.CompiledWorkspace,
    cam: *const Camera,
    state: *const lib.state.StateStore,
    t: f32,
    hover: ?[]const u8,
    min_luma: f32,
) !void {
    const lw: f32 = @floatFromInt(env.w);
    const lh: f32 = @floatFromInt(env.h);
    env.ui.beginFrame(lw, lh);
    if (hover) |hname| {
        const ci = sc.findControlIdx(hname) orelse {
            check(env, false, "{s}: control '{s}' exists", .{ name, hname });
            return;
        };
        const proj = transition_mod.projectControl(&sc.controls[ci], ci, cam.basis(), lw, lh, 1.0, -1000, -1000);
        check(env, proj != null, "{s}: control '{s}' projects on screen", .{ name, hname });
        if (proj) |p| {
            const hov = transition_mod.drawFloatingControlsEx(env.ui, env.atlas, sc.controls, cam.basis(), p.anchor_x, p.anchor_y, false, t, state, null);
            check(env, hov != null and hov.? == ci, "{s}: control '{s}' is hovered", .{ name, hname });
        }
    }
    env.ui.endFrame();

    try env.frame.evaluateWithState(sc, comp, env.atlas, cam.basis(), t, state);
    env.renderer.render(
        bench.df_headless_fbo(env.hctx),
        env.w,
        env.h,
        lw,
        lh,
        cam.basis(),
        &sc.environment,
        env.frame,
        .{},
        t,
        env.ui.dl.prims.items,
    );
    bench.df_headless_gl_finish();

    var out_buf: [256]u8 = undefined;
    const out_s = std.fmt.bufPrint(out_buf[0 .. out_buf.len - 1], "tests/out/{s}.png", .{name}) catch unreachable;
    out_buf[out_s.len] = 0;
    var mean_luma: f32 = 0;
    const saved = bench.df_headless_save_png(env.hctx, out_buf[0..out_s.len :0].ptr, &mean_luma);
    check(env, saved and mean_luma >= min_luma and mean_luma <= 0.92, "{s} -> {s} (luma={d:.3}, quads={d})", .{ name, out_s, mean_luma, env.frame.world_quads.items.len });
}

pub fn placeCamera(cam: *Camera, sc: *const lib.model.Scene, x: f32, z: f32, yaw_deg: f32, pitch_deg: f32) void {
    cam.setFromSpec(sc.camera, true);
    cam.applyGlance(yaw_deg, pitch_deg, 0.0);
    cam.seated_ctrl.scoot_offset = m.Vec3.init(x - sc.camera.seat_eye.x, 0, z - sc.camera.seat_eye.z);
    cam.goal_pose = cam.seated_ctrl.currentPose();
    cam.cur_pose = cam.goal_pose;
}

pub fn lookTo(cam: *Camera, yaw_deg: f32, pitch_deg: f32) void {
    cam.seated_ctrl.yaw = std.math.degreesToRadians(yaw_deg);
    cam.seated_ctrl.pitch = std.math.degreesToRadians(pitch_deg);
    cam.seated_ctrl.lean = 0.0;
    cam.goal_pose = cam.seated_ctrl.currentPose();
    cam.cur_pose = cam.goal_pose;
}

/// Walk `secs` seconds straight ahead (+X when yaw = -90) and return the camera's world X.
pub fn walkAhead(cam: *Camera, secs: f32) f32 {
    var t: f32 = 0;
    while (t < secs) : (t += 0.05) {
        cam.update(&.{ .move_fwd = 1.0, .viewport_h = 800 }, 0.05);
    }
    return cam.cur_pose.pos.x;
}

pub fn run(env: Env) !void {
    const gpa = env.gpa;

    // ---------------------------------------------------------------- bulkhead host
    var host = try loadScene(env, "workspaces/bulkhead.dfs");
    defer host.deinit();
    var host_comp = try evaluator.compileWorkspace(gpa, &host);
    defer host_comp.deinit();
    if (!env.renderer.uploadWorkspaceMesh(host_comp.vertices, host_comp.indices)) return error.UploadFailed;

    var state = lib.state.StateStore.init(gpa);
    defer state.deinit();
    var links = addon.LinkSet.init(gpa);
    defer links.deinit();
    links.reset(env.io, &host, "workspaces/bulkhead.dfs", &state);

    // lift + cargo bay + quincy distant remote
    check(env, links.links.items.len == 3, "bulkhead declares lift, cargo bay, and quincy remote (got {d})", .{links.links.items.len});
    check(env, host.findControlIdx("summon_lift_b_north") != null, "bulkhead has the lift summon control", .{});
    const host_nodes = host_comp.runtime_nodes.len;
    std.debug.print("lift: bulkhead nodes={d} verts={d} lights={d}\n", .{ host_nodes, host_comp.vertices.len, host.lights.len });

    // ---------------------------------------------------------------- 37: sealed lift bay + summon control
    var cam = Camera{};
    placeCamera(&cam, &host, 0.90, -2.10, -90.0, -1.0);
    try shot(env, "37_lift_bay_sealed", &host, &host_comp, &cam, &state, 1.5, "summon_lift_b_north", 0.04);

    // Blocked while sealed: the hub's walkable bounds end at x = 1.75.
    {
        var wc = Camera{};
        placeCamera(&wc, &host, 1.60, -2.10, -90.0, 0.0);
        const x = walkAhead(&wc, 3.0);
        check(env, x < 1.90, "sealed bay: walking +X stops at the hub bounds (x={d:.2})", .{x});
    }

    // ---------------------------------------------------------------- summon -> staged load stage
    const ctrl_idx = host.findControlIdx("summon_lift_b_north").?;
    const eff = try protocol_mod.activateControl(&host, ctrl_idx, &state);
    check(env, eff == .summon_link, "pressing the call pad yields a summon effect", .{});
    check(env, links.summon("lift_b_north", &state) == .started, "summon starts the load stage", .{});
    check(env, state.isSatisfied("lift_b_north_loading") and !state.isSatisfied("lift_b_north_ready"), "loading flag up, not ready yet", .{});
    check(env, links.summon("lift_b_north", &state) == .loading, "second summon reports already loading", .{});

    var t: f32 = 1.5;
    var shot_mid = false;
    var stitched = false;
    var frames: usize = 0;
    var prev_progress: f32 = 0;
    var phase_seen: [4]bool = .{ false, false, false, false };
    while (frames < 400 and !stitched) : (frames += 1) {
        const dt: f32 = 0.05;
        t += dt;
        state.step(dt);
        if (links.loadingInfo()) |li| {
            phase_seen[@backingInt(li.phase)] = true;
            if (li.progress + 1e-4 < prev_progress) check(env, false, "progress is monotonic ({d:.3} < {d:.3})", .{ li.progress, prev_progress });
            prev_progress = li.progress;
        }
        const res = links.step(env.io, dt, &host, &host_comp, &state);
        if (!shot_mid and state.get("lift_b_north_progress") > 0.5 and links.stageOf("lift_b_north").? == .loading) {
            shot_mid = true;
            check(env, !links.hasComposite(), "mid-load: nothing stitched into the scene yet", .{});
            try shot(env, "38_lift_summon_loading", &host, &host_comp, &cam, &state, t, null, 0.04);
        }
        if (res.stitched) {
            stitched = true;
            check(env, links.hasComposite(), "stitched: composite scene exists", .{});
            check(env, res.arrived_label != null, "stitched: arrival reported", .{});
        }
    }
    check(env, stitched, "load stage finished and stitched within {d} frames", .{frames});
    check(env, shot_mid, "captured a mid-load frame", .{});
    check(env, phase_seen[0] and phase_seen[1] and phase_seen[2], "load stage ran read/parse/compile phases", .{});
    check(env, state.isSatisfied("lift_b_north_ready") and !state.isSatisfied("lift_b_north_loading"), "ready flag up after stitch", .{});
    const comp_ptr = &links.composite.?;
    check(env, comp_ptr.compiled.runtime_nodes.len > host_nodes, "composite has more nodes than the bare host ({d} > {d})", .{ comp_ptr.compiled.runtime_nodes.len, host_nodes });
    check(env, comp_ptr.scene.lights.len <= evaluator.MAX_POINT_LIGHTS, "composite lights fit the renderer ({d} <= {d})", .{ comp_ptr.scene.lights.len, evaluator.MAX_POINT_LIGHTS });
    check(env, comp_ptr.scene.controls.len == host.controls.len + 4, "composite carries the 4 deck buttons ({d} controls)", .{comp_ptr.scene.controls.len});
    std.debug.print("lift: composite nodes={d} verts={d} mats={d} lights={d}\n", .{ comp_ptr.compiled.runtime_nodes.len, comp_ptr.compiled.vertices.len, comp_ptr.scene.materials.len, comp_ptr.scene.lights.len });
    if (!env.renderer.uploadWorkspaceMesh(comp_ptr.compiled.vertices, comp_ptr.compiled.indices)) return error.UploadFailed;

    // Doors still gliding: the car floor is not walkable until they are (almost) open.
    {
        var rects: [lib.MAX_EXTRA_BOUNDS]lib.WalkBounds = undefined;
        const n_closed = links.walkRects(&state, &rects);
        check(env, n_closed == 0, "floor not walkable while doors are still closing/opening (n={d})", .{n_closed});
    }
    for (0..14) |_| {
        t += 0.05;
        state.step(0.05);
        _ = links.step(env.io, 0.05, &host, &host_comp, &state);
    }
    var rects: [lib.MAX_EXTRA_BOUNDS]lib.WalkBounds = undefined;
    const n_rects = links.walkRects(&state, &rects);
    check(env, n_rects == 2, "doors open: approach lane + car floor are walkable (n={d})", .{n_rects});

    // ---------------------------------------------------------------- 39: doors open from the hub
    placeCamera(&cam, &host, 0.60, -2.10, -90.0, 0.0);
    cam.setExtraBounds(rects[0..n_rects]);
    try shot(env, "39_lift_doors_open", &comp_ptr.scene, &comp_ptr.compiled, &cam, &state, t, "summon_lift_b_north", 0.04);
    try env.frame.evaluateWithState(&comp_ptr.scene, &comp_ptr.compiled, env.atlas, cam.basis(), t, &state);
    // Sample the center and both jamb-side margins from the station side of the hull.
    for ([_]f32{ -2.72, -2.10, -1.48 }) |probe_z| {
        const hit = evaluator.raycastScene(
            &comp_ptr.scene,
            &comp_ptr.compiled,
            env.frame.world_mats.items,
            m.Vec3.init(2.90, 1.10, probe_z),
            m.Vec3.init(1.0, 0.0, 0.0),
            0.80,
        );
        check(env, hit == null, "open lift doorway z={d:.2} has no visible sheet", .{probe_z});
    }

    // ---------------------------------------------------------------- walk into the car
    {
        var wc = Camera{};
        placeCamera(&wc, &host, 1.60, -2.10, -90.0, 0.0);
        wc.setExtraBounds(rects[0..n_rects]);
        const x = walkAhead(&wc, 3.2);
        check(env, x > 4.2, "walked from the hub into the car (x={d:.2})", .{x});
        check(env, x < 5.3, "car back wall stops the player (x={d:.2})", .{x});
        // The safe car aisle remains walkable at both jamb-side edges.
        var sc2 = Camera{};
        placeCamera(&sc2, &host, 3.20, -2.10, -90.0, 0.0);
        sc2.setExtraBounds(rects[0..n_rects]);
        var tt: f32 = 0;
        while (tt < 2.0) : (tt += 0.05) sc2.update(&.{ .move_right = 1.0, .viewport_h = 800 }, 0.05);
        check(env, sc2.cur_pose.pos.z < -1.43, "lift sill keeps the player inside the safe doorway lane (z={d:.2})", .{sc2.cur_pose.pos.z});
        for ([_]f32{ -2.72, -1.48 }) |edge_z| {
            var edge_cam = Camera{};
            placeCamera(&edge_cam, &host, 1.72, edge_z, -90.0, 0.0);
            edge_cam.setExtraBounds(rects[0..n_rects]);
            const edge_x = walkAhead(&edge_cam, 0.8);
            check(env, !edge_cam.seated_ctrl.is_falling and edge_x > 3.5, "walked through lift doorway at jamb edge z={d:.2} without falling (x={d:.2})", .{ edge_z, edge_x });
        }
    }

    // ---------------------------------------------------------------- 40: inside the car, deck selector panel
    placeCamera(&cam, &host, 3.70, -2.10, -90.0, -8.0);
    cam.setExtraBounds(rects[0..n_rects]);
    try shot(env, "40_lift_car_panel", &comp_ptr.scene, &comp_ptr.compiled, &cam, &state, t + 1.0, "deck_btn_a", 0.04);

    // Look back toward the doors / floor indicator
    placeCamera(&cam, &host, 4.90, -2.10, 90.0, 12.0);
    cam.setExtraBounds(rects[0..n_rects]);
    try shot(env, "41_lift_car_doors_indicator", &comp_ptr.scene, &comp_ptr.compiled, &cam, &state, t + 1.0, null, 0.04);

    // ---------------------------------------------------------------- deck buttons
    const csc = &comp_ptr.scene;
    const deck_names = [_][]const u8{ "c", "d" };
    for (deck_names) |dn| {
        var nb: [24]u8 = undefined;
        const bname = std.fmt.bufPrint(&nb, "deck_btn_{s}", .{dn}) catch unreachable;
        const ci = csc.findControlIdx(bname) orelse {
            check(env, false, "deck button {s} exists", .{bname});
            continue;
        };
        const e2 = try protocol_mod.activateControl(csc, ci, &state);
        check(env, e2 == .summon_link, "{s}: press -> summon effect", .{bname});
        const r = links.summon(csc.controls[ci].addon, &state);
        check(env, r == .offline, "{s}: level is not connected -> rejected", .{bname});
        var fk: [24]u8 = undefined;
        const fkey = std.fmt.bufPrint(&fk, "deck_{s}_rejected", .{dn}) catch unreachable;
        check(env, state.isSatisfied(fkey), "{s}: rejection flag lit", .{fkey});
        check(env, links.stageOf(csc.controls[ci].addon).? == .idle, "{s}: nothing loaded", .{bname});
    }
    check(env, !links.hasComposite() or links.composite.?.compiled.runtime_nodes.len == comp_ptr.compiled.runtime_nodes.len, "rejections didn't change the scene", .{});
    // Show a rejection on the panel (re-trigger deck C so the flash is lit for the screenshot)
    _ = links.summon("deck_c", &state);
    state.step(0.05);
    placeCamera(&cam, &host, 3.80, -2.00, -90.0, -8.0);
    cam.setExtraBounds(rects[0..n_rects]);
    try shot(env, "42_lift_deck_rejected", &comp_ptr.scene, &comp_ptr.compiled, &cam, &state, t + 1.2, "deck_btn_c", 0.04);

    // Deck B (resident): acknowledged, never reloaded
    const b_idx = csc.findControlIdx("deck_btn_b").?;
    _ = try protocol_mod.activateControl(csc, b_idx, &state);
    check(env, links.summon("deck_b", &state) == .resident, "deck B: you are already here", .{});
    check(env, state.isSatisfied("deck_b_ready") and !state.isSatisfied("deck_b_offline"), "deck B reads as ready/connected", .{});
    for (0..8) |_| state.step(0.05);
    try shot(env, "43_lift_deck_b_here", &comp_ptr.scene, &comp_ptr.compiled, &cam, &state, t + 1.5, "deck_btn_b", 0.04);

    // Summoning again once stitched is a no-op
    check(env, links.summon("lift_b_north", &state) == .ready, "summoning a stitched lift again is a no-op", .{});

    // Nothing the link engine publishes is persisted
    {
        const saved = try lib.save.serializeStateAlloc(gpa, &state);
        defer gpa.free(saved);
        check(env, std.mem.indexOf(u8, saved, "lift_b_north") == null and std.mem.indexOf(u8, saved, "deck_") == null, "link runtime state stays out of save.zon", .{});
    }

    // ---------------------------------------------------------------- standalone lift scene
    var lift = try loadScene(env, "workspaces/lift_b_north.dfs");
    defer lift.deinit();
    var lift_comp = try evaluator.compileWorkspace(gpa, &lift);
    defer lift_comp.deinit();
    if (!env.renderer.uploadWorkspaceMesh(lift_comp.vertices, lift_comp.indices)) return error.UploadFailed;
    var state2 = lib.state.StateStore.init(gpa);
    defer state2.deinit();
    var links2 = addon.LinkSet.init(gpa);
    defer links2.deinit();
    try protocol_mod.seedSceneDefaults(&lift, &state2);
    links2.reset(env.io, &lift, "workspaces/lift_b_north.dfs", &state2);
    check(env, links2.links.items.len == 4, "standalone lift declares decks A-D as links (got {d})", .{links2.links.items.len});
    check(env, state2.isSatisfied("deck_b_current") and !state2.isSatisfied("deck_a_current"), "standalone: exactly Deck B starts current", .{});
    check(env, !state2.isSatisfied("deck_a_offline") and state2.isSatisfied("deck_c_offline") and state2.isSatisfied("deck_d_offline"), "standalone: deck A online, decks C, D report offline", .{});
    check(env, state2.isSatisfied("deck_b_ready"), "standalone: deck B is the current deck", .{});
    std.debug.print("lift: standalone nodes={d} verts={d} lights={d}\n", .{ lift_comp.runtime_nodes.len, lift_comp.vertices.len, lift.lights.len });

    var cam2 = Camera{};
    cam2.setFromSpec(lift.camera, true);
    cam2.cur_pose = cam2.goal_pose;
    try shot(env, "44_lift_standalone_car", &lift, &lift_comp, &cam2, &state2, 2.0, null, 0.04);
    placeCamera(&cam2, &lift, 0.20, -1.55, -90.0, 6.0);
    lookTo(&cam2, 180.0 - 0.0, 8.0);
    try shot(env, "45_lift_standalone_doors", &lift, &lift_comp, &cam2, &state2, 2.0, null, 0.04);

    // Summon Deck A from standalone lift and verify it loads & stitches cleanly
    var da_direct = try loadScene(env, "workspaces/deck_a.dfs");
    da_direct.deinit();
    check(env, links2.summon("deck_a", &state2) == .started, "standalone: deck A starts loading", .{});
    var da_step: usize = 0;
    while (da_step < 60) : (da_step += 1) {
        _ = links2.step(env.io, 0.05, &lift, &lift_comp, &state2);
        if (links2.stageOf("deck_a") == .ready) break;
    }
    const da_st = links2.stageOf("deck_a");
    check(env, da_st == .ready, "standalone: deck A stitched cleanly (stage={?})", .{da_st});
    addon.publishCurrentLinkGroup(&state2, &.{ "deck_a", "deck_b" }, "deck_a");
    check(env, state2.isSatisfied("deck_a_current") and !state2.isSatisfied("deck_b_current"), "Deck A arrival changes the single current-level indicator", .{});

    // Returning to resident Deck B unloads the old landing rather than leaving two levels active.
    check(env, links2.summon("deck_b", &state2) == .resident, "Deck B is selectable as the return destination", .{});
    links2.dropLink("deck_a", &state2);
    addon.publishCurrentLinkGroup(&state2, &.{ "deck_a", "deck_b" }, "deck_b");
    check(env, links2.summon("deck_a", &state2) == .loading, "immediate re-selection waits for the old composite to retire", .{});
    _ = links2.step(env.io, 0.05, &lift, &lift_comp, &state2);
    check(env, links2.stageOf("deck_a") == .idle and !state2.isSatisfied("deck_a_ready"), "returning to B removes Deck A's stitched landing", .{});
    check(env, state2.isSatisfied("deck_b_current") and !state2.isSatisfied("deck_a_current"), "return to B restores one current level", .{});
    check(env, links2.summon("deck_a", &state2) == .started, "Deck A can be selected again after the return rebuild", .{});
}

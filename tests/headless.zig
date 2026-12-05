const std = @import("std");
const lib = @import("space_lib");
const m = lib.math;
const Camera = lib.Camera;
const Renderer = lib.Renderer;
const RenderConfig = lib.RenderConfig;
const FontAtlas = lib.FontAtlas;
const UiCtx = lib.UiCtx;
const dfs_parser = lib.dfs_parser;
const evaluator = lib.evaluator;
const scene_cache = lib.scene_cache;
const transition_mod = lib.transition;
const protocol_mod = lib.protocol;
const bench = lib.bench;
const lift_phase = @import("lift_phase.zig");
const cabin_phase = @import("cabin_phase.zig");
const skiff_phase = @import("skiff_phase.zig");
const quincy_phase = @import("quincy_phase.zig");

const ViewShot = struct {
    name: []const u8,
    mode: lib.CameraMode,
    yaw_deg: f32,
    pitch_deg: f32,
    lean: f32,
    orbit_dist: f32 = 3.2,
    orbit_target: m.Vec3 = m.Vec3.init(0, 0.95, -0.30),
    t: f32 = 2.4,
    hover_first_control: bool = false,
};

fn saveCheckShot(hctx: *bench.HeadlessCtx, name: []const u8, quads: usize, min_luma: f32, failures: *usize) bool {
    var out_buf: [256]u8 = undefined;
    const out_s = std.fmt.bufPrint(out_buf[0 .. out_buf.len - 1], "tests/out/{s}.png", .{name}) catch unreachable;
    out_buf[out_s.len] = 0;
    const out_z: [*:0]const u8 = out_buf[0..out_s.len :0].ptr;

    var mean_luma: f32 = 0;
    if (!bench.df_headless_save_png(hctx, out_z, &mean_luma)) {
        std.debug.print("headless: FAIL could not save {s}\n", .{out_s});
        failures.* += 1;
        return false;
    }
    const ok = (mean_luma >= min_luma and mean_luma <= 0.92);
    std.debug.print("smoke: {s} {s} -> {s} (luma={d:.3}, quads={d})\n", .{
        if (ok) "PASS" else "FAIL",
        name,
        out_s,
        mean_luma,
        quads,
    });
    if (!ok) failures.* += 1;
    return ok;
}

pub fn main(init: std.process.Init) !u8 {
    const gpa = init.gpa;
    const io = init.io;
    lib.gpu.df_time_setup();

    const W: c_int = 1280;
    const H: c_int = 800;
    const LW: f32 = @floatFromInt(W);
    const LH: f32 = @floatFromInt(H);

    const hctx = bench.df_headless_create(W, H) orelse {
        std.debug.print("headless: failed to create headless EGL 4.3 context\n", .{});
        return 1;
    };
    defer bench.df_headless_destroy(hctx);

    var atlas = FontAtlas.build("JetBrains Mono", 40, 1024) orelse
        FontAtlas.build("Adwaita Mono", 40, 1024) orelse
        FontAtlas.build("monospace", 40, 1024) orelse
        FontAtlas.build("sans-serif", 40, 1024) orelse {
        std.debug.print("headless: failed to build SDF font atlas\n", .{});
        return 1;
    };
    defer atlas.deinit();

    var renderer = Renderer{};
    if (!renderer.init(&atlas)) {
        std.debug.print("headless: renderer.init failed\n", .{});
        return 1;
    }
    defer renderer.deinit();
    std.debug.print("headless: GL = {s} ({d}x MSAA)\n", .{ renderer.renderer_name, renderer.active_samples });

    std.Io.Dir.cwd().createDirPath(io, "tests/out") catch {};

    var cache = scene_cache.SceneCache.init(gpa, 1, 8 * 1024 * 1024);
    defer cache.deinit();

    var ui = UiCtx.init(gpa);
    defer ui.deinit();

    const scene_path = "workspaces/spaceship.dfs";
    const src = try std.Io.Dir.cwd().readFileAllocOptions(io, scene_path, gpa, .limited(4 * 1024 * 1024), .of(u8), 0);
    defer gpa.free(src);
    const office_hash = scene_cache.SceneCache.hashSource(src);

    var parsed = try dfs_parser.parseScene(gpa, src, scene_path);
    var sc = switch (parsed) {
        .ok => |s| s,
        .err => |*e| {
            defer e.deinit();
            std.debug.print("headless: parse error: {s}\n", .{e.diag.message});
            return 1;
        },
    };
    errdefer sc.deinit();

    var comp = try evaluator.compileWorkspace(gpa, &sc);
    errdefer comp.deinit();

    if (!renderer.uploadWorkspaceMesh(comp.vertices, comp.indices)) {
        std.debug.print("headless: mesh upload failed\n", .{});
        return 1;
    }

    std.debug.print(
        "headless: compiled '{s}' -> {d} nodes, {d} verts, {d} tris, {d} controls\n",
        .{ sc.name, comp.runtime_nodes.len, comp.vertices.len, comp.triangleCount(), sc.controls.len },
    );

    const office_shots = [_]ViewShot{
        .{ .name = "01_seated_desk", .mode = .seated, .yaw_deg = 0.0, .pitch_deg = -7.5, .lean = 0.0, .t = 2.4 },
        .{ .name = "02_left_shelves", .mode = .seated, .yaw_deg = 42.0, .pitch_deg = -3.0, .lean = 0.06, .t = 3.1 },
        .{ .name = "03_right_bots", .mode = .seated, .yaw_deg = -48.0, .pitch_deg = -9.0, .lean = 0.06, .t = 4.2 },
        .{ .name = "04_space_window", .mode = .seated, .yaw_deg = 12.0, .pitch_deg = 13.0, .lean = 0.12, .t = 5.0 },
        .{ .name = "05_cabin_orbit", .mode = .orbit, .yaw_deg = -26.0, .pitch_deg = -18.0, .lean = 0.0, .orbit_dist = 2.85, .orbit_target = m.Vec3.init(-0.05, 1.02, -0.25), .t = 6.0 },
        .{ .name = "06_office_door_control", .mode = .seated, .yaw_deg = 180.0, .pitch_deg = 3.5, .lean = 0.0, .t = 3.5, .hover_first_control = true },
    };

    var frame = evaluator.FrameState.init(gpa);
    defer frame.deinit();

    var failures: usize = 0;

    for (office_shots) |sh| {
        var cam = Camera{};
        cam.setFromSpec(sc.camera, true);
        if (sh.mode.isGrounded()) {
            cam.applyGlance(sh.yaw_deg, sh.pitch_deg, sh.lean);
            cam.cur_pose = cam.goal_pose;
        } else {
            cam.setMode(.orbit);
            cam.orbit_ctrl.target = sh.orbit_target;
            cam.orbit_ctrl.distance = sh.orbit_dist;
            cam.orbit_ctrl.yaw = std.math.degreesToRadians(sh.yaw_deg);
            cam.orbit_ctrl.pitch = std.math.degreesToRadians(sh.pitch_deg);
            cam.goal_pose = cam.orbit_ctrl.currentPose();
            cam.cur_pose = cam.goal_pose;
        }

        ui.beginFrame(LW, LH);
        if (sh.hover_first_control and sc.controls.len > 0) {
            const proj = transition_mod.projectControl(&sc.controls[0], 0, cam.basis(), LW, LH, 1.0, -1000, -1000) orelse {
                std.debug.print("headless: FAIL office door control did not project on screen\n", .{});
                return 1;
            };
            const hovered = transition_mod.drawFloatingControls(
                &ui,
                &atlas,
                sc.controls,
                cam.basis(),
                proj.anchor_x,
                proj.anchor_y,
                false,
                sh.t,
            );
            if (hovered == null) {
                std.debug.print("headless: FAIL office door control was not detected as hovered\n", .{});
                return 1;
            }
        }
        ui.endFrame();

        try frame.evaluate(&sc, &comp, &atlas, cam.basis(), sh.t);
        renderer.render(
            bench.df_headless_fbo(hctx),
            W,
            H,
            LW,
            LH,
            cam.basis(),
            &sc.environment,
            &frame,
            .{},
            sh.t,
            ui.dl.prims.items,
        );
        bench.df_headless_gl_finish();
        _ = saveCheckShot(hctx, sh.name, frame.world_quads.items.len, 0.04, &failures);
    }

    // Simulate pressing Space while hovering the office door control -> cutscene + loading screen!
    var trans_cam = Camera{};
    trans_cam.setFromSpec(sc.camera, true);
    trans_cam.applyGlance(180.0, -2.0, 0.04);
    trans_cam.cur_pose = trans_cam.goal_pose;

    const corridor_path = try scene_cache.resolveScenePath(gpa, scene_path, sc.controls[0].target_scene);
    defer gpa.free(corridor_path);

    var tr = try transition_mod.SceneTransition.start(gpa, &sc.controls[0], corridor_path, trans_cam.cur_pose, sc.name);
    defer tr.deinit();

    var rcfg = RenderConfig{};
    // Step into .loading phase and render the fixed transition / loading screen
    _ = tr.step(0.64, &trans_cam, &rcfg.scene_brightness);
    _ = tr.step(0.18, &trans_cam, &rcfg.scene_brightness);
    ui.beginFrame(LW, LH);
    tr.drawOverlay(&ui, &atlas);
    tr.markLoadingFrameRendered();
    ui.endFrame();

    try frame.evaluate(&sc, &comp, &atlas, trans_cam.basis(), 3.5);
    renderer.render(
        bench.df_headless_fbo(hctx),
        W,
        H,
        LW,
        LH,
        trans_cam.basis(),
        &sc.environment,
        &frame,
        rcfg,
        3.5,
        ui.dl.prims.items,
    );
    bench.df_headless_gl_finish();
    _ = saveCheckShot(hctx, "07_airlock_transition", frame.world_quads.items.len, 0.02, &failures);

    // Load corridor.dfs and shelve office in bounded SceneCache
    const corr_src = try std.Io.Dir.cwd().readFileAllocOptions(io, corridor_path, gpa, .limited(4 * 1024 * 1024), .of(u8), 0);
    defer gpa.free(corr_src);
    const corr_hash = scene_cache.SceneCache.hashSource(corr_src);

    var corr_parsed = try dfs_parser.parseScene(gpa, corr_src, corridor_path);
    var corr_sc = switch (corr_parsed) {
        .ok => |s| s,
        .err => |*e| {
            defer e.deinit();
            std.debug.print("headless: corridor parse error: {s}\n", .{e.diag.message});
            return 1;
        },
    };
    errdefer corr_sc.deinit();

    var corr_comp = try evaluator.compileWorkspace(gpa, &corr_sc);
    errdefer corr_comp.deinit();

    if (!renderer.uploadWorkspaceMesh(corr_comp.vertices, corr_comp.indices)) {
        std.debug.print("headless: corridor mesh upload failed\n", .{});
        return 1;
    }

    // Shelve office in bounded cache
    cache.shelveOrUnload(scene_path, office_hash, sc, comp);

    std.debug.print(
        "headless: compiled '{s}' -> {d} nodes, {d} verts, {d} tris, {d} controls (cache={d})\n",
        .{ corr_sc.name, corr_comp.runtime_nodes.len, corr_comp.vertices.len, corr_comp.triangleCount(), corr_sc.controls.len, cache.count() },
    );

    // Finish arrival transition into hallway
    tr.onSceneLoaded(&corr_sc, &trans_cam, false, cache.count());
    while (tr.step(0.10, &trans_cam, &rcfg.scene_brightness) != .finished) {}

    // Render 08_corridor_hallway (arrived outside Bay 04 looking down Deck B Corridor)
    ui.beginFrame(LW, LH);
    _ = transition_mod.drawFloatingControls(&ui, &atlas, corr_sc.controls, trans_cam.basis(), -1000, -1000, false, 2.0);
    ui.endFrame();

    try frame.evaluate(&corr_sc, &corr_comp, &atlas, trans_cam.basis(), 2.0);
    renderer.render(
        bench.df_headless_fbo(hctx),
        W,
        H,
        LW,
        LH,
        trans_cam.basis(),
        &corr_sc.environment,
        &frame,
        .{},
        2.0,
        ui.dl.prims.items,
    );
    bench.df_headless_gl_finish();
    _ = saveCheckShot(hctx, "08_corridor_hallway", frame.world_quads.items.len, 0.04, &failures);

    // Render 09_corridor_office_door (turning toward Bay 04 door & hovering return control!)
    trans_cam.applyGlance(62.0, 1.5, 0.0);
    trans_cam.cur_pose = trans_cam.goal_pose;

    ui.beginFrame(LW, LH);
    const back_proj = transition_mod.projectControl(&corr_sc.controls[0], 0, trans_cam.basis(), LW, LH, 1.0, -1000, -1000) orelse {
        std.debug.print("headless: FAIL corridor office return control did not project\n", .{});
        corr_comp.deinit();
        corr_sc.deinit();
        return 1;
    };
    const back_hov = transition_mod.drawFloatingControls(
        &ui,
        &atlas,
        corr_sc.controls,
        trans_cam.basis(),
        back_proj.anchor_x,
        back_proj.anchor_y,
        false,
        3.2,
    );
    if (back_hov == null) {
        std.debug.print("headless: FAIL corridor office return control was not detected as hovered\n", .{});
        corr_comp.deinit();
        corr_sc.deinit();
        return 1;
    }
    ui.endFrame();

    try frame.evaluate(&corr_sc, &corr_comp, &atlas, trans_cam.basis(), 3.2);
    renderer.render(
        bench.df_headless_fbo(hctx),
        W,
        H,
        LW,
        LH,
        trans_cam.basis(),
        &corr_sc.environment,
        &frame,
        .{},
        3.2,
        ui.dl.prims.items,
    );
    bench.df_headless_gl_finish();
    _ = saveCheckShot(hctx, "09_corridor_office_door", frame.world_quads.items.len, 0.04, &failures);

    // Render 10_corridor_north_bulkhead (walked to north end of corridor, hovering bulkhead control!)
    if (corr_sc.controls.len < 2) {
        std.debug.print("headless: FAIL expected >= 2 controls in corridor.dfs\n", .{});
        corr_comp.deinit();
        corr_sc.deinit();
        return 1;
    }
    trans_cam.seated_ctrl.seat_anchor = m.Vec3.init(0.0, 1.56, -5.20);
    trans_cam.home.seat_eye = trans_cam.seated_ctrl.seat_anchor;
    trans_cam.applyGlance(0.0, -2.5, 0.0);
    trans_cam.cur_pose = trans_cam.goal_pose;

    ui.beginFrame(LW, LH);
    const north_proj = transition_mod.projectControl(&corr_sc.controls[1], 1, trans_cam.basis(), LW, LH, 1.0, -1000, -1000) orelse {
        std.debug.print("headless: FAIL corridor north bulkhead control did not project\n", .{});
        corr_comp.deinit();
        corr_sc.deinit();
        return 1;
    };
    const north_hov = transition_mod.drawFloatingControls(
        &ui,
        &atlas,
        corr_sc.controls,
        trans_cam.basis(),
        north_proj.anchor_x,
        north_proj.anchor_y,
        false,
        4.0,
    );
    if (north_hov == null or north_hov.? != 1) {
        std.debug.print("headless: FAIL corridor north bulkhead control was not detected as hovered\n", .{});
        corr_comp.deinit();
        corr_sc.deinit();
        return 1;
    }
    ui.endFrame();

    try frame.evaluate(&corr_sc, &corr_comp, &atlas, trans_cam.basis(), 4.0);
    renderer.render(
        bench.df_headless_fbo(hctx),
        W,
        H,
        LW,
        LH,
        trans_cam.basis(),
        &corr_sc.environment,
        &frame,
        .{},
        4.0,
        ui.dl.prims.items,
    );
    bench.df_headless_gl_finish();
    _ = saveCheckShot(hctx, "10_corridor_north_bulkhead", frame.world_quads.items.len, 0.04, &failures);

    // Transition from Corridor -> Bulkhead Chamber (3rd room: exercises SceneCache LRU eviction of Office!)
    const bulkhead_path = try scene_cache.resolveScenePath(gpa, corridor_path, corr_sc.controls[1].target_scene);
    defer gpa.free(bulkhead_path);

    var tr_bulk = try transition_mod.SceneTransition.start(gpa, &corr_sc.controls[1], bulkhead_path, trans_cam.cur_pose, corr_sc.name);
    defer tr_bulk.deinit();

    _ = tr_bulk.step(0.64, &trans_cam, &rcfg.scene_brightness);
    tr_bulk.markLoadingFrameRendered();
    if (tr_bulk.step(0.05, &trans_cam, &rcfg.scene_brightness) != .ready_to_load) {
        std.debug.print("headless: FAIL expected ready_to_load for bulkhead transition\n", .{});
        corr_comp.deinit();
        corr_sc.deinit();
        return 1;
    }

    const bulk_src = try std.Io.Dir.cwd().readFileAllocOptions(io, bulkhead_path, gpa, .limited(4 * 1024 * 1024), .of(u8), 0);
    defer gpa.free(bulk_src);
    const bulk_hash = scene_cache.SceneCache.hashSource(bulk_src);

    var bulk_parsed = try dfs_parser.parseScene(gpa, bulk_src, bulkhead_path);
    var bulk_sc = switch (bulk_parsed) {
        .ok => |s| s,
        .err => |*e| {
            defer e.deinit();
            std.debug.print("headless: bulkhead parse error: {s}\n", .{e.diag.message});
            corr_comp.deinit();
            corr_sc.deinit();
            return 1;
        },
    };
    errdefer bulk_sc.deinit();

    var bulk_comp = try evaluator.compileWorkspace(gpa, &bulk_sc);
    errdefer bulk_comp.deinit();

    if (!renderer.uploadWorkspaceMesh(bulk_comp.vertices, bulk_comp.indices)) {
        std.debug.print("headless: bulkhead mesh upload failed\n", .{});
        corr_comp.deinit();
        corr_sc.deinit();
        return 1;
    }

    // Shelving Corridor with max_inactive = 1 must evict & free Office so RAM stays bounded!
    cache.shelveOrUnload(corridor_path, corr_hash, corr_sc, corr_comp);
    if (cache.count() != 1 or cache.evictions != 1 or cache.totalBytes() > cache.max_bytes) {
        std.debug.print(
            "headless: FAIL expected bounded cache count=1 evictions=1, got count={d} evictions={d} bytes={d}\n",
            .{ cache.count(), cache.evictions, cache.totalBytes() },
        );
        failures += 1;
    }

    std.debug.print(
        "headless: compiled '{s}' -> {d} nodes, {d} verts, {d} tris, {d} controls (cache={d}, evictions={d})\n",
        .{ bulk_sc.name, bulk_comp.runtime_nodes.len, bulk_comp.vertices.len, bulk_comp.triangleCount(), bulk_sc.controls.len, cache.count(), cache.evictions },
    );

    tr_bulk.onSceneLoaded(&bulk_sc, &trans_cam, false, cache.count());
    while (tr_bulk.step(0.10, &trans_cam, &rcfg.scene_brightness) != .finished) {}

    // Render 11_bulkhead_hub (arrived at .from_corridor inside Sector B-North Pressure Bulkhead)
    ui.beginFrame(LW, LH);
    _ = transition_mod.drawFloatingControls(&ui, &atlas, bulk_sc.controls, trans_cam.basis(), -1000, -1000, false, 2.2);
    ui.endFrame();

    try frame.evaluate(&bulk_sc, &bulk_comp, &atlas, trans_cam.basis(), 2.2);
    renderer.render(
        bench.df_headless_fbo(hctx),
        W,
        H,
        LW,
        LH,
        trans_cam.basis(),
        &bulk_sc.environment,
        &frame,
        .{},
        2.2,
        ui.dl.prims.items,
    );
    bench.df_headless_gl_finish();
    _ = saveCheckShot(hctx, "11_bulkhead_hub", frame.world_quads.items.len, 0.04, &failures);

    // Render 12_bulkhead_telemetry (glancing at Pressure Telemetry Console & Starboard Airlock/Rack)
    trans_cam.applyGlance(-32.0, -6.0, 0.14);
    trans_cam.cur_pose = trans_cam.goal_pose;
    ui.beginFrame(LW, LH);
    ui.endFrame();
    try frame.evaluate(&bulk_sc, &bulk_comp, &atlas, trans_cam.basis(), 3.0);
    renderer.render(
        bench.df_headless_fbo(hctx),
        W,
        H,
        LW,
        LH,
        trans_cam.basis(),
        &bulk_sc.environment,
        &frame,
        .{},
        3.0,
        ui.dl.prims.items,
    );
    bench.df_headless_gl_finish();
    _ = saveCheckShot(hctx, "12_bulkhead_telemetry", frame.world_quads.items.len, 0.04, &failures);

    // Render 13_bulkhead_viewport (glancing at Port Armored Hull Observation Slit & Pressure Manifold)
    trans_cam.applyGlance(52.0, 2.5, 0.10);
    trans_cam.cur_pose = trans_cam.goal_pose;
    ui.beginFrame(LW, LH);
    ui.endFrame();
    try frame.evaluate(&bulk_sc, &bulk_comp, &atlas, trans_cam.basis(), 3.8);
    renderer.render(
        bench.df_headless_fbo(hctx),
        W,
        H,
        LW,
        LH,
        trans_cam.basis(),
        &bulk_sc.environment,
        &frame,
        .{},
        3.8,
        ui.dl.prims.items,
    );
    bench.df_headless_gl_finish();
    _ = saveCheckShot(hctx, "13_bulkhead_viewport", frame.world_quads.items.len, 0.04, &failures);

    // Render 14_bulkhead_return_door (turning toward South return door & hovering Return to Corridor control!)
    trans_cam.applyGlance(165.0, 2.0, 0.0);
    trans_cam.cur_pose = trans_cam.goal_pose;

    ui.beginFrame(LW, LH);
    const bulk_ret_proj = transition_mod.projectControl(&bulk_sc.controls[0], 0, trans_cam.basis(), LW, LH, 1.0, -1000, -1000) orelse {
        std.debug.print("headless: FAIL bulkhead return door control did not project\n", .{});
        bulk_comp.deinit();
        bulk_sc.deinit();
        return 1;
    };
    const bulk_ret_hov = transition_mod.drawFloatingControls(
        &ui,
        &atlas,
        bulk_sc.controls,
        trans_cam.basis(),
        bulk_ret_proj.anchor_x,
        bulk_ret_proj.anchor_y,
        false,
        4.6,
    );
    if (bulk_ret_hov == null or bulk_ret_hov.? != 0) {
        std.debug.print("headless: FAIL bulkhead return door control was not detected as hovered\n", .{});
        bulk_comp.deinit();
        bulk_sc.deinit();
        return 1;
    }
    ui.endFrame();

    try frame.evaluate(&bulk_sc, &bulk_comp, &atlas, trans_cam.basis(), 4.6);
    renderer.render(
        bench.df_headless_fbo(hctx),
        W,
        H,
        LW,
        LH,
        trans_cam.basis(),
        &bulk_sc.environment,
        &frame,
        .{},
        4.6,
        ui.dl.prims.items,
    );
    bench.df_headless_gl_finish();
    _ = saveCheckShot(hctx, "14_bulkhead_return_door", frame.world_quads.items.len, 0.04, &failures);

    // Transition back Bulkhead -> Corridor (.from_bulkhead) hitting bounded SceneCache!
    var tr_back_corr = try transition_mod.SceneTransition.start(gpa, &bulk_sc.controls[0], corridor_path, trans_cam.cur_pose, bulk_sc.name);
    defer tr_back_corr.deinit();
    _ = tr_back_corr.step(0.64, &trans_cam, &rcfg.scene_brightness);
    tr_back_corr.markLoadingFrameRendered();
    _ = tr_back_corr.step(0.05, &trans_cam, &rcfg.scene_brightness);

    const corr_hit = cache.take(corridor_path, corr_hash) orelse {
        std.debug.print("headless: FAIL expected cache hit when returning from bulkhead to corridor\n", .{});
        bulk_comp.deinit();
        bulk_sc.deinit();
        return 1;
    };
    var ret_corr_sc = corr_hit.scene;
    var ret_corr_comp = corr_hit.compiled;
    if (!renderer.uploadWorkspaceMesh(ret_corr_comp.vertices, ret_corr_comp.indices)) {
        ret_corr_comp.deinit();
        ret_corr_sc.deinit();
        bulk_comp.deinit();
        bulk_sc.deinit();
        return 1;
    }
    cache.shelveOrUnload(bulkhead_path, bulk_hash, bulk_sc, bulk_comp);

    tr_back_corr.onSceneLoaded(&ret_corr_sc, &trans_cam, true, cache.count());
    while (tr_back_corr.step(0.10, &trans_cam, &rcfg.scene_brightness) != .finished) {}

    // Render 15_corridor_from_bulkhead (arrived at .from_bulkhead facing +Z south down Deck B Corridor!)
    ui.beginFrame(LW, LH);
    _ = transition_mod.drawFloatingControls(&ui, &atlas, ret_corr_sc.controls, trans_cam.basis(), -1000, -1000, false, 5.2);
    ui.endFrame();
    try frame.evaluate(&ret_corr_sc, &ret_corr_comp, &atlas, trans_cam.basis(), 5.2);
    renderer.render(
        bench.df_headless_fbo(hctx),
        W,
        H,
        LW,
        LH,
        trans_cam.basis(),
        &ret_corr_sc.environment,
        &frame,
        .{},
        5.2,
        ui.dl.prims.items,
    );
    bench.df_headless_gl_finish();
    _ = saveCheckShot(hctx, "15_corridor_from_bulkhead", frame.world_quads.items.len, 0.04, &failures);

    // Confirm Office was evicted during Bulkhead visit, and returning to Office evicts Bulkhead cleanly
    if (cache.take(scene_path, office_hash) != null) {
        std.debug.print("headless: FAIL expected office to have been evicted after 3-room journey\n", .{});
        failures += 1;
    }
    const reloaded_off_parsed = try dfs_parser.parseScene(gpa, src, scene_path);
    var reloaded_off_sc = reloaded_off_parsed.ok;
    var reloaded_off_comp = try evaluator.compileWorkspace(gpa, &reloaded_off_sc);
    cache.shelveOrUnload(corridor_path, corr_hash, ret_corr_sc, ret_corr_comp);
    if (cache.count() != 1 or cache.evictions != 2) {
        std.debug.print("headless: FAIL expected cache count=1 evictions=2 after returning to office, got count={d} evictions={d}\n", .{ cache.count(), cache.evictions });
        failures += 1;
    }
    reloaded_off_comp.deinit();
    reloaded_off_sc.deinit();

    // =========================================================================
    // Phase 2: Sector B-North Unseal Protocol -> Sector C-FWD Bridge Spine!
    // =========================================================================
    var p_state = protocol_mod.StateStore.init(gpa);
    defer p_state.deinit();

    var b2_parsed = try dfs_parser.parseScene(gpa, bulk_src, bulkhead_path);
    var b2_sc = switch (b2_parsed) {
        .ok => |s| s,
        .err => |*e| {
            defer e.deinit();
            std.debug.print("headless: bulkhead re-parse error: {s}\n", .{e.diag.message});
            return 1;
        },
    };
    errdefer b2_sc.deinit();

    var b2_comp = try evaluator.compileWorkspace(gpa, &b2_sc);
    errdefer b2_comp.deinit();

    if (!renderer.uploadWorkspaceMesh(b2_comp.vertices, b2_comp.indices)) {
        return 1;
    }

    var p_cam = Camera{};
    p_cam.setFromSpec(b2_sc.camera, true);

    // 16_bulkhead_protocol_hud: Sealed Forward Blast Gate + live Protocol Checklist + hover tech tip
    ui.beginFrame(LW, LH);
    const gate_ctrl_idx = b2_sc.findControlIdx("enter_bridge_spine") orelse {
        std.debug.print("headless: FAIL missing enter_bridge_spine control in bulkhead.dfs\n", .{});
        return 1;
    };
    const gate_proj = transition_mod.projectControl(&b2_sc.controls[gate_ctrl_idx], gate_ctrl_idx, p_cam.basis(), LW, LH, 1.0, -1000, -1000) orelse {
        std.debug.print("headless: FAIL enter_bridge_spine did not project\n", .{});
        return 1;
    };
    _ = transition_mod.drawFloatingControlsEx(
        &ui,
        &atlas,
        b2_sc.controls,
        p_cam.basis(),
        gate_proj.anchor_x,
        gate_proj.anchor_y,
        false,
        2.0,
        &p_state,
        protocol_mod.activeProtocolControlIdx(&b2_sc, &p_state),
    );
    _ = protocol_mod.drawGuideHud(&ui, &atlas, &b2_sc, &p_state, 14.0, 14.0, false);
    ui.endFrame();

    try frame.evaluateWithState(&b2_sc, &b2_comp, &atlas, p_cam.basis(), 2.0, &p_state);
    renderer.render(bench.df_headless_fbo(hctx), W, H, LW, LH, p_cam.basis(), &b2_sc.environment, &frame, .{}, 2.0, ui.dl.prims.items);
    bench.df_headless_gl_finish();
    _ = saveCheckShot(hctx, "16_bulkhead_protocol_hud", frame.world_quads.items.len, 0.04, &failures);

    // Execute Step 1 (Atmos Manifold) & Step 2 (Harmonics Computer)
    const manifold_idx = b2_sc.findControlIdx("use_atmos_manifold") orelse return 1;
    _ = try protocol_mod.activateControl(&b2_sc, manifold_idx, &p_state);
    const harm_comp_idx = b2_sc.findComputerIdx("harmonics_rack") orelse return 1;
    _ = try protocol_mod.executeComputerAction(&b2_sc, harm_comp_idx, 0, &p_state);
    for (0..10) |_| p_state.step(0.10);

    // 17_bulkhead_seal_computer: Interactive Seal Matrix Computer Modal ready to unseal!
    const seal_comp_idx = b2_sc.findComputerIdx("seal_matrix") orelse return 1;
    p_cam.applyGlance(-26.0, -5.0, 0.10);
    p_cam.cur_pose = p_cam.goal_pose;
    ui.beginFrame(LW, LH);
    _ = protocol_mod.drawComputerModal(&ui, &atlas, &b2_sc.computers[seal_comp_idx], &p_state, 3.2);
    ui.endFrame();
    try frame.evaluateWithState(&b2_sc, &b2_comp, &atlas, p_cam.basis(), 3.2, &p_state);
    renderer.render(bench.df_headless_fbo(hctx), W, H, LW, LH, p_cam.basis(), &b2_sc.environment, &frame, .{}, 3.2, ui.dl.prims.items);
    bench.df_headless_gl_finish();
    _ = saveCheckShot(hctx, "17_bulkhead_seal_computer", frame.world_quads.items.len, 0.03, &failures);

    // Execute Step 3 (Unseal Forward Blast Gate -> retracts dogging bars & hydraulic rams!)
    const unseal_eff = try protocol_mod.executeComputerAction(&b2_sc, seal_comp_idx, 1, &p_state);
    if (!unseal_eff.close_modal or !p_state.isSatisfied("spine_unlocked")) {
        std.debug.print("headless: FAIL expected spine_unlocked after Seal Matrix command\n", .{});
        return 1;
    }
    for (0..12) |_| p_state.step(0.10);

    // 18_bulkhead_gate_unsealed: Dogging bars open, rams retracted, plaque [OPEN], portal unlocked!
    p_cam.setFromSpec(b2_sc.camera, true);
    p_cam.applyGlance(4.0, -2.0, 0.0);
    p_cam.cur_pose = p_cam.goal_pose;
    const open_proj = transition_mod.projectControl(&b2_sc.controls[gate_ctrl_idx], gate_ctrl_idx, p_cam.basis(), LW, LH, 1.0, -1000, -1000) orelse return 1;
    ui.beginFrame(LW, LH);
    _ = transition_mod.drawFloatingControlsEx(
        &ui,
        &atlas,
        b2_sc.controls,
        p_cam.basis(),
        open_proj.anchor_x,
        open_proj.anchor_y,
        false,
        4.0,
        &p_state,
        protocol_mod.activeProtocolControlIdx(&b2_sc, &p_state),
    );
    _ = protocol_mod.drawGuideHud(&ui, &atlas, &b2_sc, &p_state, 14.0, 14.0, false);
    ui.endFrame();
    try frame.evaluateWithState(&b2_sc, &b2_comp, &atlas, p_cam.basis(), 4.0, &p_state);
    renderer.render(bench.df_headless_fbo(hctx), W, H, LW, LH, p_cam.basis(), &b2_sc.environment, &frame, .{}, 4.0, ui.dl.prims.items);
    bench.df_headless_gl_finish();
    _ = saveCheckShot(hctx, "18_bulkhead_gate_unsealed", frame.world_quads.items.len, 0.04, &failures);

    // Transition through Forward Blast Gate -> Sector C-FWD // Bridge Spine (bridge_spine.dfs)!
    const spine_eff = try protocol_mod.activateControl(&b2_sc, gate_ctrl_idx, &p_state);
    if (spine_eff != .begin_transition) {
        std.debug.print("headless: FAIL expected begin_transition on unsealed forward blast gate\n", .{});
        return 1;
    }
    const spine_path = try scene_cache.resolveScenePath(gpa, bulkhead_path, b2_sc.controls[gate_ctrl_idx].target_scene);
    defer gpa.free(spine_path);

    var tr_spine = try transition_mod.SceneTransition.start(gpa, &b2_sc.controls[gate_ctrl_idx], spine_path, p_cam.cur_pose, b2_sc.name);
    defer tr_spine.deinit();
    _ = tr_spine.step(0.64, &p_cam, &rcfg.scene_brightness);
    tr_spine.markLoadingFrameRendered();
    _ = tr_spine.step(0.05, &p_cam, &rcfg.scene_brightness);

    const spine_src = try std.Io.Dir.cwd().readFileAllocOptions(io, spine_path, gpa, .limited(4 * 1024 * 1024), .of(u8), 0);
    defer gpa.free(spine_src);
    var spine_parsed = try dfs_parser.parseScene(gpa, spine_src, spine_path);
    var spine_sc = switch (spine_parsed) {
        .ok => |s| s,
        .err => |*e| {
            defer e.deinit();
            std.debug.print("headless: bridge_spine parse error: {s}\n", .{e.diag.message});
            return 1;
        },
    };
    defer spine_sc.deinit();

    var spine_comp = try evaluator.compileWorkspace(gpa, &spine_sc);
    defer spine_comp.deinit();

    if (!renderer.uploadWorkspaceMesh(spine_comp.vertices, spine_comp.indices)) {
        return 1;
    }
    cache.shelveOrUnload(bulkhead_path, bulk_hash, b2_sc, b2_comp);

    std.debug.print(
        "headless: compiled '{s}' -> {d} nodes, {d} verts, {d} tris, {d} controls, {d} computers\n",
        .{ spine_sc.name, spine_comp.runtime_nodes.len, spine_comp.vertices.len, spine_comp.triangleCount(), spine_sc.controls.len, spine_sc.computers.len },
    );

    tr_spine.onSceneLoaded(&spine_sc, &p_cam, false, cache.count());
    while (tr_spine.step(0.10, &p_cam, &rcfg.scene_brightness) != .finished) {}

    // 19_bridge_spine_catwalk: Arrived at .from_bulkhead facing down Bridge Spine + Room Tech Guide!
    ui.beginFrame(LW, LH);
    _ = transition_mod.drawFloatingControlsEx(&ui, &atlas, spine_sc.controls, p_cam.basis(), -1000, -1000, false, 2.4, &p_state, null);
    _ = protocol_mod.drawGuideHud(&ui, &atlas, &spine_sc, &p_state, 14.0, 14.0, false);
    ui.endFrame();
    try frame.evaluateWithState(&spine_sc, &spine_comp, &atlas, p_cam.basis(), 2.4, &p_state);
    renderer.render(bench.df_headless_fbo(hctx), W, H, LW, LH, p_cam.basis(), &spine_sc.environment, &frame, .{}, 2.4, ui.dl.prims.items);
    bench.df_headless_gl_finish();
    _ = saveCheckShot(hctx, "19_bridge_spine_catwalk", frame.world_quads.items.len, 0.04, &failures);

    // 20_bridge_spine_astrogation: Interactive Astrogation Computer + lock L4 vector & beacon boost!
    const astro_comp_idx = spine_sc.findComputerIdx("astrogation_console") orelse return 1;
    p_cam.seated_ctrl.seat_anchor = m.Vec3.init(-0.35, 1.58, -0.35);
    p_cam.applyGlance(32.0, -6.0, 0.10);
    p_cam.cur_pose = p_cam.goal_pose;
    ui.beginFrame(LW, LH);
    _ = protocol_mod.drawComputerModal(&ui, &atlas, &spine_sc.computers[astro_comp_idx], &p_state, 3.6);
    ui.endFrame();
    try frame.evaluateWithState(&spine_sc, &spine_comp, &atlas, p_cam.basis(), 3.6, &p_state);
    renderer.render(bench.df_headless_fbo(hctx), W, H, LW, LH, p_cam.basis(), &spine_sc.environment, &frame, .{}, 3.6, ui.dl.prims.items);
    bench.df_headless_gl_finish();
    _ = saveCheckShot(hctx, "20_bridge_spine_astrogation", frame.world_quads.items.len, 0.03, &failures);

    _ = try protocol_mod.executeComputerAction(&spine_sc, astro_comp_idx, 0, &p_state);
    _ = try protocol_mod.executeComputerAction(&spine_sc, astro_comp_idx, 1, &p_state);
    const comms_comp_idx = spine_sc.findComputerIdx("bridge_comms_console") orelse return 1;
    _ = try protocol_mod.executeComputerAction(&spine_sc, comms_comp_idx, 0, &p_state);
    _ = try protocol_mod.executeComputerAction(&spine_sc, comms_comp_idx, 1, &p_state);
    for (0..12) |_| p_state.step(0.10);

    // 21_bridge_spine_comms_bot: Starboard Comms Desk, Watch-Bot MOTE-7 & Pre-Cleared Forward Bridge Hatch!
    p_cam.seated_ctrl.seat_anchor = m.Vec3.init(0.15, 1.58, 0.20);
    p_cam.applyGlance(-34.0, -5.0, 0.08);
    p_cam.cur_pose = p_cam.goal_pose;
    ui.beginFrame(LW, LH);
    _ = transition_mod.drawFloatingControlsEx(&ui, &atlas, spine_sc.controls, p_cam.basis(), -1000, -1000, false, 4.8, &p_state, null);
    ui.endFrame();
    try frame.evaluateWithState(&spine_sc, &spine_comp, &atlas, p_cam.basis(), 4.8, &p_state);
    renderer.render(bench.df_headless_fbo(hctx), W, H, LW, LH, p_cam.basis(), &spine_sc.environment, &frame, .{}, 4.8, ui.dl.prims.items);
    bench.df_headless_gl_finish();
    _ = saveCheckShot(hctx, "21_bridge_spine_comms_bot", frame.world_quads.items.len, 0.04, &failures);

    // 22_bridge_spine_canopy: Sweeping Port Panoramic Canopy view of Ringed Gas Giant Tau-9!
    p_cam.seated_ctrl.seat_anchor = m.Vec3.init(0.20, 1.58, 0.85);
    p_cam.applyGlance(72.0, 2.5, 0.08);
    p_cam.cur_pose = p_cam.goal_pose;
    ui.beginFrame(LW, LH);
    ui.endFrame();
    try frame.evaluateWithState(&spine_sc, &spine_comp, &atlas, p_cam.basis(), 5.6, &p_state);
    renderer.render(bench.df_headless_fbo(hctx), W, H, LW, LH, p_cam.basis(), &spine_sc.environment, &frame, .{}, 5.6, ui.dl.prims.items);
    bench.df_headless_gl_finish();
    _ = saveCheckShot(hctx, "22_bridge_spine_canopy", frame.world_quads.items.len, 0.04, &failures);

    // =========================================================================
    // Phase 3: Floating E-Ink Tablet & AeriesOS Light Edition VM Smoke Renders!
    // =========================================================================
    const tab_parsed = try dfs_parser.parseScene(gpa, src, scene_path);
    var tab_sc = tab_parsed.ok;
    defer tab_sc.deinit();
    var tab_comp = try evaluator.compileWorkspace(gpa, &tab_sc);
    defer tab_comp.deinit();
    if (!renderer.uploadWorkspaceMesh(tab_comp.vertices, tab_comp.indices)) return 1;

    var desk_cam = Camera{};
    desk_cam.setFromSpec(tab_sc.camera, true);

    var tablet = try lib.Tablet.create(gpa);
    defer tablet.destroy();

    // Advance VM past POST into AeriesOS Light Edition Home Launcher
    for (0..30) |_| tablet.step(0.05);
    tablet.vm.display.flash_timer = 0.0;

    // 23_floating_tablet_preview: Floating tablet hovering over Bay 04 workstation
    ui.beginFrame(LW, LH);
    _ = tablet.drawUi(&ui, &atlas, 2.4);
    ui.endFrame();
    renderer.setUiImage(@intCast(lib.eink.WIDTH), @intCast(lib.eink.HEIGHT), tablet.rgbaFrame());
    try frame.evaluate(&tab_sc, &tab_comp, &atlas, desk_cam.basis(), 2.4);
    renderer.render(bench.df_headless_fbo(hctx), W, H, LW, LH, desk_cam.basis(), &tab_sc.environment, &frame, .{}, 2.4, ui.dl.prims.items);
    bench.df_headless_gl_finish();
    _ = saveCheckShot(hctx, "23_floating_tablet_preview", frame.world_quads.items.len, 0.04, &failures);

    // 24_tablet_aeriesos_launcher: Full Tablet View with Hardware Controls (Power Off, Reboot, Vol+/-)
    tablet.expanded = true;
    tablet.vm.volumeUp(); // Trigger Volume OSD on AeriesOS!
    tablet.step(0.05);
    tablet.vm.display.flash_timer = 0.0;

    ui.beginFrame(LW, LH);
    _ = tablet.drawUi(&ui, &atlas, 2.6);
    ui.endFrame();
    renderer.setUiImage(@intCast(lib.eink.WIDTH), @intCast(lib.eink.HEIGHT), tablet.rgbaFrame());
    renderer.render(bench.df_headless_fbo(hctx), W, H, LW, LH, desk_cam.basis(), &tab_sc.environment, &frame, .{}, 2.6, ui.dl.prims.items);
    bench.df_headless_gl_finish();
    _ = saveCheckShot(hctx, "24_tablet_aeriesos_launcher", frame.world_quads.items.len, 0.04, &failures);

    // 25_tablet_mancala_game: Launch Mancala in VM & sow first pit!
    tablet.vm.hw_vol_changed = false;
    for (0..35) |_| tablet.step(0.05); // Clear volume OSD
    tablet.vm.setPointer(90, 75, true, true, false);
    tablet.step(0.016);
    tablet.vm.setPointer(90, 75, false, false, true);
    tablet.step(0.016);
    // Sow pit 2 for Extra Turn!
    tablet.vm.setPointer(161, 155, true, true, false);
    tablet.step(0.016);
    tablet.vm.setPointer(161, 155, false, false, true);
    for (0..18) |_| tablet.step(0.05);
    tablet.vm.display.flash_timer = 0.0;

    ui.beginFrame(LW, LH);
    _ = tablet.drawUi(&ui, &atlas, 3.0);
    ui.endFrame();
    renderer.setUiImage(@intCast(lib.eink.WIDTH), @intCast(lib.eink.HEIGHT), tablet.rgbaFrame());
    renderer.render(bench.df_headless_fbo(hctx), W, H, LW, LH, desk_cam.basis(), &tab_sc.environment, &frame, .{}, 3.0, ui.dl.prims.items);
    bench.df_headless_gl_finish();
    _ = saveCheckShot(hctx, "25_tablet_mancala_game", frame.world_quads.items.len, 0.04, &failures);

    // 26_tablet_mini_notes: Return Home -> Open Mini Notes on 5-level E-Ink!
    tablet.vm.setPointer(25, 10, true, true, false);
    tablet.step(0.016);
    tablet.vm.setPointer(25, 10, false, false, true);
    tablet.step(0.016);
    tablet.vm.setPointer(90, 170, true, true, false);
    tablet.step(0.016);
    tablet.vm.setPointer(90, 170, false, false, true);
    tablet.step(0.05);
    tablet.vm.display.flash_timer = 0.0;

    ui.beginFrame(LW, LH);
    _ = tablet.drawUi(&ui, &atlas, 3.4);
    ui.endFrame();
    renderer.setUiImage(@intCast(lib.eink.WIDTH), @intCast(lib.eink.HEIGHT), tablet.rgbaFrame());
    renderer.render(bench.df_headless_fbo(hctx), W, H, LW, LH, desk_cam.basis(), &tab_sc.environment, &frame, .{}, 3.4, ui.dl.prims.items);
    bench.df_headless_gl_finish();
    _ = saveCheckShot(hctx, "26_tablet_mini_notes", frame.world_quads.items.len, 0.04, &failures);

    // =========================================================================
    // Phase 4: Cabin Lamp Pullchains (Desk + Floor) & Save Persistence!
    // =========================================================================
    var lamp_state = protocol_mod.StateStore.init(gpa);
    defer lamp_state.deinit();
    try protocol_mod.seedSceneDefaults(&tab_sc, &lamp_state);

    const desk_lamp_idx = tab_sc.findControlIdx("desk_lamp_pullchain") orelse {
        std.debug.print("headless: FAIL missing desk_lamp_pullchain control in spaceship.dfs\n", .{});
        return 1;
    };
    const floor_lamp_idx = tab_sc.findControlIdx("floor_lamp_pullchain") orelse {
        std.debug.print("headless: FAIL missing floor_lamp_pullchain control in spaceship.dfs\n", .{});
        return 1;
    };

    // 27_cabin_desk_lamp_pullchain: Seated view hovering desk lamp pullchain (ON)
    desk_cam.setFromSpec(tab_sc.camera, true);
    const desk_proj = transition_mod.projectControl(&tab_sc.controls[desk_lamp_idx], desk_lamp_idx, desk_cam.basis(), LW, LH, 1.0, -1000, -1000) orelse {
        std.debug.print("headless: FAIL desk_lamp_pullchain did not project in seated view\n", .{});
        return 1;
    };
    ui.beginFrame(LW, LH);
    const desk_hov = transition_mod.drawFloatingControlsEx(
        &ui,
        &atlas,
        tab_sc.controls,
        desk_cam.basis(),
        desk_proj.anchor_x,
        desk_proj.anchor_y,
        false,
        2.4,
        &lamp_state,
        null,
    );
    _ = protocol_mod.drawGuideHud(&ui, &atlas, &tab_sc, &lamp_state, 14.0, 14.0, false);
    ui.endFrame();
    if (desk_hov == null or desk_hov.? != desk_lamp_idx) {
        std.debug.print("headless: FAIL desk_lamp_pullchain anchor hover was not detected\n", .{});
        return 1;
    }

    try frame.evaluateWithState(&tab_sc, &tab_comp, &atlas, desk_cam.basis(), 2.4, &lamp_state);
    renderer.render(bench.df_headless_fbo(hctx), W, H, LW, LH, desk_cam.basis(), &tab_sc.environment, &frame, .{}, 2.4, ui.dl.prims.items);
    bench.df_headless_gl_finish();
    var desk_on_luma: f32 = 0;
    _ = bench.df_headless_save_png(hctx, "tests/out/27_cabin_desk_lamp_pullchain.png", &desk_on_luma);
    std.debug.print("smoke: PASS 27_cabin_desk_lamp_pullchain -> tests/out/27_cabin_desk_lamp_pullchain.png (luma={d:.3})\n", .{desk_on_luma});

    // Pull desk lamp pullchain -> turns OFF, save to temp save.zon & reload into fresh StateStore!
    _ = try protocol_mod.activateControl(&tab_sc, desk_lamp_idx, &lamp_state);
    const tmp_save_path = "tests/out/test_cabin_save.zon";
    defer std.Io.Dir.cwd().deleteFile(io, tmp_save_path) catch {};
    try lib.save.saveStateToDisk(gpa, io, tmp_save_path, &lamp_state);

    var reloaded_state = protocol_mod.StateStore.init(gpa);
    defer reloaded_state.deinit();
    if (!(try lib.save.loadStateFromDisk(gpa, io, tmp_save_path, &reloaded_state))) {
        std.debug.print("headless: FAIL expected save file load to succeed\n", .{});
        return 1;
    }
    try protocol_mod.seedSceneDefaults(&tab_sc, &reloaded_state);

    // 28_cabin_desk_lamp_off: Reloaded from save.zon with desk lamp OFF (prompt now offers "Turn On Lamp")
    ui.beginFrame(LW, LH);
    _ = transition_mod.drawFloatingControlsEx(
        &ui,
        &atlas,
        tab_sc.controls,
        desk_cam.basis(),
        desk_proj.anchor_x,
        desk_proj.anchor_y,
        false,
        2.6,
        &reloaded_state,
        null,
    );
    _ = protocol_mod.drawGuideHud(&ui, &atlas, &tab_sc, &reloaded_state, 14.0, 14.0, false);
    ui.endFrame();
    try frame.evaluateWithState(&tab_sc, &tab_comp, &atlas, desk_cam.basis(), 2.6, &reloaded_state);
    renderer.render(bench.df_headless_fbo(hctx), W, H, LW, LH, desk_cam.basis(), &tab_sc.environment, &frame, .{}, 2.6, ui.dl.prims.items);
    bench.df_headless_gl_finish();
    var desk_off_luma: f32 = 0;
    _ = bench.df_headless_save_png(hctx, "tests/out/28_cabin_desk_lamp_off.png", &desk_off_luma);
    if (desk_off_luma >= desk_on_luma - 0.005) {
        std.debug.print("headless: FAIL expected desk lamp OFF luma ({d:.4}) < ON luma ({d:.4})\n", .{ desk_off_luma, desk_on_luma });
        failures += 1;
    } else {
        std.debug.print("smoke: PASS 28_cabin_desk_lamp_off -> tests/out/28_cabin_desk_lamp_off.png (luma={d:.3} < {d:.3})\n", .{ desk_off_luma, desk_on_luma });
    }

    // 29_cabin_floor_lamp_pullchain & 30_cabin_floor_lamp_off: Rear corner floor lamp pullchain ON -> OFF!
    var corner_cam = Camera{};
    corner_cam.setFromSpec(tab_sc.camera, true);
    corner_cam.applyGlance(118.0, 4.0, 0.0);
    corner_cam.cur_pose = corner_cam.goal_pose;

    const floor_proj = transition_mod.projectControl(&tab_sc.controls[floor_lamp_idx], floor_lamp_idx, corner_cam.basis(), LW, LH, 1.0, -1000, -1000) orelse {
        std.debug.print("headless: FAIL floor_lamp_pullchain did not project when facing rear corner\n", .{});
        return 1;
    };
    ui.beginFrame(LW, LH);
    const floor_hov = transition_mod.drawFloatingControlsEx(
        &ui,
        &atlas,
        tab_sc.controls,
        corner_cam.basis(),
        floor_proj.anchor_x,
        floor_proj.anchor_y,
        false,
        3.0,
        &reloaded_state,
        null,
    );
    ui.endFrame();
    if (floor_hov == null or floor_hov.? != floor_lamp_idx) {
        std.debug.print("headless: FAIL floor_lamp_pullchain hover was not detected\n", .{});
        return 1;
    }

    try frame.evaluateWithState(&tab_sc, &tab_comp, &atlas, corner_cam.basis(), 3.0, &reloaded_state);
    renderer.render(bench.df_headless_fbo(hctx), W, H, LW, LH, corner_cam.basis(), &tab_sc.environment, &frame, .{}, 3.0, ui.dl.prims.items);
    bench.df_headless_gl_finish();
    var floor_on_luma: f32 = 0;
    _ = bench.df_headless_save_png(hctx, "tests/out/29_cabin_floor_lamp_pullchain.png", &floor_on_luma);
    std.debug.print("smoke: PASS 29_cabin_floor_lamp_pullchain -> tests/out/29_cabin_floor_lamp_pullchain.png (luma={d:.3})\n", .{floor_on_luma});

    _ = try protocol_mod.activateControl(&tab_sc, floor_lamp_idx, &reloaded_state);
    for (0..10) |_| reloaded_state.step(0.10);
    ui.beginFrame(LW, LH);
    _ = transition_mod.drawFloatingControlsEx(
        &ui,
        &atlas,
        tab_sc.controls,
        corner_cam.basis(),
        floor_proj.anchor_x,
        floor_proj.anchor_y,
        false,
        3.2,
        &reloaded_state,
        null,
    );
    ui.endFrame();
    try frame.evaluateWithState(&tab_sc, &tab_comp, &atlas, corner_cam.basis(), 3.2, &reloaded_state);
    renderer.render(bench.df_headless_fbo(hctx), W, H, LW, LH, corner_cam.basis(), &tab_sc.environment, &frame, .{}, 3.2, ui.dl.prims.items);
    bench.df_headless_gl_finish();
    var floor_off_luma: f32 = 0;
    _ = bench.df_headless_save_png(hctx, "tests/out/30_cabin_floor_lamp_off.png", &floor_off_luma);
    if (floor_off_luma >= floor_on_luma - 0.008) {
        std.debug.print("headless: FAIL expected floor lamp OFF luma ({d:.4}) < ON luma ({d:.4})\n", .{ floor_off_luma, floor_on_luma });
        failures += 1;
    } else {
        std.debug.print("smoke: PASS 30_cabin_floor_lamp_off -> tests/out/30_cabin_floor_lamp_off.png (luma={d:.3} < {d:.3})\n", .{ floor_off_luma, floor_on_luma });
    }

    // =========================================================================
    // Phase 5: Bridge Spine Clearance -> Sector C-01 Command Bridge & Return!
    // =========================================================================
    const spine2_src = try std.Io.Dir.cwd().readFileAllocOptions(io, spine_path, gpa, .limited(4 * 1024 * 1024), .of(u8), 0);
    defer gpa.free(spine2_src);
    const spine2_hash = scene_cache.SceneCache.hashSource(spine2_src);
    var spine2_parsed = try dfs_parser.parseScene(gpa, spine2_src, spine_path);
    var spine2_sc = switch (spine2_parsed) {
        .ok => |s| s,
        .err => |*e| {
            defer e.deinit();
            std.debug.print("headless: bridge_spine re-parse error: {s}\n", .{e.diag.message});
            return 1;
        },
    };
    errdefer spine2_sc.deinit();

    var spine2_comp = try evaluator.compileWorkspace(gpa, &spine2_sc);
    errdefer spine2_comp.deinit();
    if (!renderer.uploadWorkspaceMesh(spine2_comp.vertices, spine2_comp.indices)) return 1;

    const cmd_door_idx = spine2_sc.findControlIdx("enter_command_bridge") orelse {
        std.debug.print("headless: FAIL missing enter_command_bridge control in bridge_spine.dfs\n", .{});
        return 1;
    };

    // Verify p_state (which so far only completed pre-check in Phase 2!) still keeps the door sealed
    const pre_only = try protocol_mod.activateControl(&spine2_sc, cmd_door_idx, &p_state);
    if (pre_only == .begin_transition) {
        std.debug.print("headless: FAIL enter_command_bridge transitioned before bridge_clearance_ok was established\n", .{});
        return 1;
    }

    // Establish Command Bridge Clearance (action [3] = index 2 on bridge_comms_console)
    const comms2_idx = spine2_sc.findComputerIdx("bridge_comms_console") orelse return 1;
    const clear_act_eff = try protocol_mod.executeComputerAction(&spine2_sc, comms2_idx, 2, &p_state);
    if (!clear_act_eff.close_modal or !p_state.isSatisfied("bridge_precheck_ok & bridge_clearance_ok")) {
        std.debug.print("headless: FAIL expected bridge_precheck_ok & bridge_clearance_ok after clearance command\n", .{});
        return 1;
    }
    for (0..12) |_| p_state.step(0.10);

    // 31_bridge_spine_hatch_cleared: Officer double doors parted, [CLEARED • OPEN] plaque, UNSEALED portal!
    var c_cam = Camera{};
    c_cam.setFromSpec(spine2_sc.camera, true);
    c_cam.seated_ctrl.seat_anchor = m.Vec3.init(0.0, 1.58, -2.85);
    c_cam.applyGlance(0.0, -1.5, 0.0);
    c_cam.cur_pose = c_cam.goal_pose;
    const cmd_door_proj = transition_mod.projectControl(&spine2_sc.controls[cmd_door_idx], cmd_door_idx, c_cam.basis(), LW, LH, 1.0, -1000, -1000) orelse {
        std.debug.print("headless: FAIL enter_command_bridge did not project\n", .{});
        return 1;
    };
    ui.beginFrame(LW, LH);
    _ = transition_mod.drawFloatingControlsEx(
        &ui,
        &atlas,
        spine2_sc.controls,
        c_cam.basis(),
        cmd_door_proj.anchor_x,
        cmd_door_proj.anchor_y,
        false,
        5.2,
        &p_state,
        protocol_mod.activeProtocolControlIdx(&spine2_sc, &p_state),
    );
    _ = protocol_mod.drawGuideHud(&ui, &atlas, &spine2_sc, &p_state, 14.0, 14.0, false);
    ui.endFrame();
    try frame.evaluateWithState(&spine2_sc, &spine2_comp, &atlas, c_cam.basis(), 5.2, &p_state);
    renderer.render(bench.df_headless_fbo(hctx), W, H, LW, LH, c_cam.basis(), &spine2_sc.environment, &frame, .{}, 5.2, ui.dl.prims.items);
    bench.df_headless_gl_finish();
    _ = saveCheckShot(hctx, "31_bridge_spine_hatch_cleared", frame.world_quads.items.len, 0.04, &failures);

    // Transition through Forward Officer Hatch -> Sector C-01 // Command Bridge (command_bridge.dfs)!
    const enter_cmd_eff = try protocol_mod.activateControl(&spine2_sc, cmd_door_idx, &p_state);
    if (enter_cmd_eff != .begin_transition) {
        std.debug.print("headless: FAIL expected begin_transition on cleared Command Bridge hatch\n", .{});
        return 1;
    }
    const bridge_path = try scene_cache.resolveScenePath(gpa, spine_path, spine2_sc.controls[cmd_door_idx].target_scene);
    defer gpa.free(bridge_path);

    var tr_bridge = try transition_mod.SceneTransition.start(gpa, &spine2_sc.controls[cmd_door_idx], bridge_path, c_cam.cur_pose, spine2_sc.name);
    defer tr_bridge.deinit();
    _ = tr_bridge.step(0.64, &c_cam, &rcfg.scene_brightness);
    tr_bridge.markLoadingFrameRendered();
    _ = tr_bridge.step(0.05, &c_cam, &rcfg.scene_brightness);

    const bridge_src = try std.Io.Dir.cwd().readFileAllocOptions(io, bridge_path, gpa, .limited(4 * 1024 * 1024), .of(u8), 0);
    defer gpa.free(bridge_src);
    const bridge_hash = scene_cache.SceneCache.hashSource(bridge_src);
    var bridge_parsed = try dfs_parser.parseScene(gpa, bridge_src, bridge_path);
    var bridge_sc = switch (bridge_parsed) {
        .ok => |s| s,
        .err => |*e| {
            defer e.deinit();
            std.debug.print("headless: command_bridge parse error: {s}\n", .{e.diag.message});
            return 1;
        },
    };
    errdefer bridge_sc.deinit();

    var bridge_comp = try evaluator.compileWorkspace(gpa, &bridge_sc);
    errdefer bridge_comp.deinit();
    if (!renderer.uploadWorkspaceMesh(bridge_comp.vertices, bridge_comp.indices)) return 1;
    cache.shelveOrUnload(spine_path, spine2_hash, spine2_sc, spine2_comp);

    try protocol_mod.seedSceneDefaults(&bridge_sc, &p_state);
    std.debug.print(
        "headless: compiled '{s}' -> {d} nodes, {d} verts, {d} tris, {d} controls, {d} computers\n",
        .{ bridge_sc.name, bridge_comp.runtime_nodes.len, bridge_comp.vertices.len, bridge_comp.triangleCount(), bridge_sc.controls.len, bridge_sc.computers.len },
    );

    tr_bridge.onSceneLoaded(&bridge_sc, &c_cam, false, cache.count());
    while (tr_bridge.step(0.10, &c_cam, &rcfg.scene_brightness) != .finished) {}

    // 32_command_bridge_bow_canopy: Arrived at .from_bridge_spine overlooking Holo-Orrery & Tau-9 Bow Canopy!
    ui.beginFrame(LW, LH);
    _ = transition_mod.drawFloatingControlsEx(&ui, &atlas, bridge_sc.controls, c_cam.basis(), -1000, -1000, false, 2.4, &p_state, null);
    _ = protocol_mod.drawGuideHud(&ui, &atlas, &bridge_sc, &p_state, 14.0, 14.0, false);
    ui.endFrame();
    try frame.evaluateWithState(&bridge_sc, &bridge_comp, &atlas, c_cam.basis(), 2.4, &p_state);
    renderer.render(bench.df_headless_fbo(hctx), W, H, LW, LH, c_cam.basis(), &bridge_sc.environment, &frame, .{}, 2.4, ui.dl.prims.items);
    bench.df_headless_gl_finish();
    _ = saveCheckShot(hctx, "32_command_bridge_bow_canopy", frame.world_quads.items.len, 0.04, &failures);

    // 33_command_bridge_holo_modal: Open Command Holo-Orrery Console & activate Bridge Watch + Holo Overdrive!
    const holo_comp_idx = bridge_sc.findComputerIdx("command_holo_console") orelse return 1;
    _ = try protocol_mod.executeComputerAction(&bridge_sc, holo_comp_idx, 0, &p_state);
    _ = try protocol_mod.executeComputerAction(&bridge_sc, holo_comp_idx, 1, &p_state);
    const helm_comp_idx = bridge_sc.findComputerIdx("helm_flight_console") orelse return 1;
    _ = try protocol_mod.executeComputerAction(&bridge_sc, helm_comp_idx, 0, &p_state);
    const ops_comp_idx = bridge_sc.findComputerIdx("ring_ops_console") orelse return 1;
    _ = try protocol_mod.executeComputerAction(&bridge_sc, ops_comp_idx, 0, &p_state);
    _ = try protocol_mod.executeComputerAction(&bridge_sc, ops_comp_idx, 1, &p_state);
    for (0..12) |_| p_state.step(0.10);

    ui.beginFrame(LW, LH);
    _ = protocol_mod.drawComputerModal(&ui, &atlas, &bridge_sc.computers[holo_comp_idx], &p_state, 3.6);
    ui.endFrame();
    try frame.evaluateWithState(&bridge_sc, &bridge_comp, &atlas, c_cam.basis(), 3.6, &p_state);
    renderer.render(bench.df_headless_fbo(hctx), W, H, LW, LH, c_cam.basis(), &bridge_sc.environment, &frame, .{}, 3.6, ui.dl.prims.items);
    bench.df_headless_gl_finish();
    _ = saveCheckShot(hctx, "33_command_bridge_holo_modal", frame.world_quads.items.len, 0.03, &failures);

    // 34_command_bridge_helm_ops: Forward Pit angle showing Helm, Ops, MOTE-0, Holo-Orrery & Tau-9!
    c_cam.seated_ctrl.seat_anchor = m.Vec3.init(-0.95, 1.62, 1.35);
    c_cam.applyGlance(-18.0, -4.5, 0.08);
    c_cam.cur_pose = c_cam.goal_pose;
    ui.beginFrame(LW, LH);
    _ = transition_mod.drawFloatingControlsEx(&ui, &atlas, bridge_sc.controls, c_cam.basis(), -1000, -1000, false, 4.4, &p_state, null);
    ui.endFrame();
    try frame.evaluateWithState(&bridge_sc, &bridge_comp, &atlas, c_cam.basis(), 4.4, &p_state);
    renderer.render(bench.df_headless_fbo(hctx), W, H, LW, LH, c_cam.basis(), &bridge_sc.environment, &frame, .{}, 4.4, ui.dl.prims.items);
    bench.df_headless_gl_finish();
    _ = saveCheckShot(hctx, "34_command_bridge_helm_ops", frame.world_quads.items.len, 0.04, &failures);

    // 35_command_bridge_return_hatch: Turn aft (180°) & hover Return to Bridge Spine officer hatch!
    c_cam.setFromSpec(bridge_sc.camera, true);
    c_cam.applyGlance(180.0, -2.0, 0.0);
    c_cam.cur_pose = c_cam.goal_pose;
    const bridge_ret_idx = bridge_sc.findControlIdx("return_to_bridge_spine") orelse return 1;
    const bridge_ret_proj = transition_mod.projectControl(&bridge_sc.controls[bridge_ret_idx], bridge_ret_idx, c_cam.basis(), LW, LH, 1.0, -1000, -1000) orelse {
        std.debug.print("headless: FAIL return_to_bridge_spine did not project\n", .{});
        return 1;
    };
    ui.beginFrame(LW, LH);
    const bridge_ret_hov = transition_mod.drawFloatingControlsEx(
        &ui,
        &atlas,
        bridge_sc.controls,
        c_cam.basis(),
        bridge_ret_proj.anchor_x,
        bridge_ret_proj.anchor_y,
        false,
        5.0,
        &p_state,
        null,
    );
    ui.endFrame();
    if (bridge_ret_hov == null or bridge_ret_hov.? != bridge_ret_idx) {
        std.debug.print("headless: FAIL return_to_bridge_spine hover was not detected\n", .{});
        return 1;
    }
    try frame.evaluateWithState(&bridge_sc, &bridge_comp, &atlas, c_cam.basis(), 5.0, &p_state);
    renderer.render(bench.df_headless_fbo(hctx), W, H, LW, LH, c_cam.basis(), &bridge_sc.environment, &frame, .{}, 5.0, ui.dl.prims.items);
    bench.df_headless_gl_finish();
    _ = saveCheckShot(hctx, "35_command_bridge_return_hatch", frame.world_quads.items.len, 0.04, &failures);

    // Transition back Command Bridge -> Bridge Spine (.from_command_bridge) hitting SceneCache!
    var tr_back_spine = try transition_mod.SceneTransition.start(gpa, &bridge_sc.controls[bridge_ret_idx], spine_path, c_cam.cur_pose, bridge_sc.name);
    defer tr_back_spine.deinit();
    _ = tr_back_spine.step(0.64, &c_cam, &rcfg.scene_brightness);
    tr_back_spine.markLoadingFrameRendered();
    _ = tr_back_spine.step(0.05, &c_cam, &rcfg.scene_brightness);

    const spine_hit = cache.take(spine_path, spine2_hash) orelse {
        std.debug.print("headless: FAIL expected cache hit when returning from command_bridge to bridge_spine\n", .{});
        return 1;
    };
    var ret_spine_sc = spine_hit.scene;
    defer ret_spine_sc.deinit();
    var ret_spine_comp = spine_hit.compiled;
    defer ret_spine_comp.deinit();
    if (!renderer.uploadWorkspaceMesh(ret_spine_comp.vertices, ret_spine_comp.indices)) return 1;
    cache.shelveOrUnload(bridge_path, bridge_hash, bridge_sc, bridge_comp);

    tr_back_spine.onSceneLoaded(&ret_spine_sc, &c_cam, true, cache.count());
    while (tr_back_spine.step(0.10, &c_cam, &rcfg.scene_brightness) != .finished) {}

    // 36_bridge_spine_from_bridge: Arrived at .from_command_bridge facing aft (+Z) down the Spine Catwalk!
    ui.beginFrame(LW, LH);
    _ = transition_mod.drawFloatingControlsEx(&ui, &atlas, ret_spine_sc.controls, c_cam.basis(), -1000, -1000, false, 5.8, &p_state, null);
    ui.endFrame();
    try frame.evaluateWithState(&ret_spine_sc, &ret_spine_comp, &atlas, c_cam.basis(), 5.8, &p_state);
    renderer.render(bench.df_headless_fbo(hctx), W, H, LW, LH, c_cam.basis(), &ret_spine_sc.environment, &frame, .{}, 5.8, ui.dl.prims.items);
    bench.df_headless_gl_finish();
    _ = saveCheckShot(hctx, "36_bridge_spine_from_bridge", frame.world_quads.items.len, 0.04, &failures);

    // =========================================================================
    // Phase 6: LIFT B-NORTH add-on link (summon -> staged load -> stitch -> doors -> deck panel)
    // =========================================================================
    try lift_phase.run(.{
        .gpa = gpa,
        .io = io,
        .hctx = hctx,
        .renderer = &renderer,
        .atlas = &atlas,
        .ui = &ui,
        .frame = &frame,
        .failures = &failures,
        .w = W,
        .h = H,
    });

    // =========================================================================
    // Phase 7: CABIN B-02 add-on link (door pad -> load -> stitch -> walk in/out -> fridge, hotplate, bathroom)
    // =========================================================================
    try cabin_phase.run(.{
        .gpa = gpa,
        .io = io,
        .hctx = hctx,
        .renderer = &renderer,
        .atlas = &atlas,
        .ui = &ui,
        .frame = &frame,
        .failures = &failures,
        .w = W,
        .h = H,
    });

    // =========================================================================
    // Phase 8: CARGO BAY 02 + skiff board-gated hangar
    // =========================================================================
    try skiff_phase.run(.{
        .gpa = gpa,
        .io = io,
        .hctx = hctx,
        .renderer = &renderer,
        .atlas = &atlas,
        .ui = &ui,
        .frame = &frame,
        .failures = &failures,
        .w = W,
        .h = H,
    });

    // =========================================================================
    // Phase 9: Quincy's Trading Post hub + tile streamer
    // =========================================================================
    try quincy_phase.run(.{
        .gpa = gpa,
        .io = io,
        .hctx = hctx,
        .renderer = &renderer,
        .atlas = &atlas,
        .ui = &ui,
        .frame = &frame,
        .failures = &failures,
        .w = W,
        .h = H,
    });

    if (failures > 0) return 1;
    return 0;
}

//! Smoke phase: Cargo Bay 02 add-on + board-gated hangar + skiff launch interlock.

const std = @import("std");
const lib = @import("space_lib");
const lift = @import("lift_phase.zig");
const protocol_mod = lib.protocol;
const addon = lib.addon;
const vehicle = lib.vehicle;
const evaluator = lib.evaluator;

const Env = lift.Env;
const check = lift.check;
const shot = lift.shot;
const placeCamera = lift.placeCamera;

pub fn run(env: Env) !void {
    const gpa = env.gpa;

    var host = try lift.loadScene(env, "workspaces/bulkhead.dfs");
    defer host.deinit();
    var host_comp = try evaluator.compileWorkspace(gpa, &host);
    defer host_comp.deinit();
    if (!env.renderer.uploadWorkspaceMesh(host_comp.vertices, host_comp.indices)) return error.UploadFailed;

    var state = lib.state.StateStore.init(gpa);
    defer state.deinit();
    vehicle.seedEconomy(&state);

    var links = addon.LinkSet.init(gpa);
    defer links.deinit();
    links.reset(env.io, &host, "workspaces/bulkhead.dfs", &state);

    check(env, host.findControlIdx("summon_cargo_bay02") != null, "bulkhead has cargo bay summon", .{});
    check(env, host.findAddon("cargo_bay02") != null, "bulkhead declares cargo_bay02 add-on", .{});

    var cam = lib.Camera{};
    placeCamera(&cam, &host, 1.20, 0.0, -90.0, -2.0);
    try shot(env, "70_cargo_bay_sealed", &host, &host_comp, &cam, &state, 1.0, "summon_cargo_bay02", 0.04);

    const ctrl_idx = host.findControlIdx("summon_cargo_bay02").?;
    const eff = try protocol_mod.activateControl(&host, ctrl_idx, &state);
    check(env, eff == .summon_link, "cargo pad summons link", .{});
    const started = links.summon("cargo_bay02", &state);
    check(env, started == .started or started == .loading or started == .ready, "cargo summon accepted", .{});

    var stitched = false;
    var frames: usize = 0;
    while (frames < 400 and !stitched) : (frames += 1) {
        state.step(0.05);
        const res = links.step(env.io, 0.05, &host, &host_comp, &state);
        if (res.stitched) stitched = true;
    }
    check(env, stitched, "cargo bay stitched into bulkhead", .{});
    const comp_ptr = &links.composite.?;
    if (!env.renderer.uploadWorkspaceMesh(comp_ptr.compiled.vertices, comp_ptr.compiled.indices)) return error.UploadFailed;
    try shot(env, "71_cargo_bay_open", &comp_ptr.scene, &comp_ptr.compiled, &cam, &state, 3.0, null, 0.04);

    var bay = try lift.loadScene(env, "workspaces/cargo_bay_02.dfs");
    defer bay.deinit();
    check(env, bay.findAddon("skiff_cockpit") != null, "bay declares the skiff cockpit add-on", .{});
    check(env, bay.findControlIdx("fuel_hose") != null, "fuel hose stays in the bay", .{});
    check(env, bay.findControlIdx("open_hangar") == null, "exterior doors are not a bay-floor control", .{});
    check(env, bay.findControlIdx("fuel_line_coupling") != null, "fuel line is a bay-floor control", .{});
    check(env, bay.computers.len > 0 and bay.computers[0].actions.len >= 1, "bay console has the station-door command", .{});
    var fuel_on_console = false;
    for (bay.computers[0].actions) |act| {
        if (std.mem.eql(u8, act.toggle_var, vehicle.FUEL_LINE_VAR)) fuel_on_console = true;
    }
    check(env, !fuel_on_console, "fuel line is not a console command", .{});

    try state.set(vehicle.FUEL_LINE_VAR, 1.0);
    const seal_cmd = try protocol_mod.executeComputerAction(&bay, 0, 0, &state);
    check(env, seal_cmd.state_changed, "console can seal the station before boarding", .{});
    check(env, state.get("station_sealed") >= 0.5, "station doors shut from the console", .{});
    check(env, !vehicle.bayVents(true, false, false), "sealing before boarding does not vent the bay", .{});
    _ = try protocol_mod.executeComputerAction(&bay, 0, 0, &state);
    check(env, state.get("station_sealed") < 0.5, "console can reopen the station doors", .{});

    const line_i = bay.findControlIdx("fuel_line_coupling").?;
    const pull = try protocol_mod.activateControl(&bay, line_i, &state);
    switch (pull) {
        .activated_tech => |at| check(env, at.state_changed and !at.toggled_on, "hand disconnect pulls the nozzle off the port", .{}),
        else => check(env, false, "hand disconnect pulls the nozzle off the port", .{}),
    }
    check(env, !vehicle.fuelLineConnected(&state), "fuel line is off the port", .{});
    const reconnect = try protocol_mod.activateControl(&bay, line_i, &state);
    switch (reconnect) {
        .activated_tech => |at| check(env, at.state_changed and at.toggled_on, "hand connect seats the nozzle again", .{}),
        else => check(env, false, "hand connect seats the nozzle again", .{}),
    }
    check(env, vehicle.fuelLineConnected(&state), "fuel line is back on the port", .{});

    var pit = try lift.loadScene(env, "workspaces/skiff_cockpit.dfs");
    defer pit.deinit();
    check(env, pit.findControlIdx("open_hangar") != null, "hangar remote is in the cockpit", .{});
    check(env, pit.findControlIdx("disembark_skiff") != null, "disembark is in the cockpit", .{});

    const hangar = pit.findControlIdx("open_hangar").?;
    const locked = try protocol_mod.activateControl(&pit, hangar, &state);
    check(env, locked == .activated_tech, "hangar locked toast when not boarded", .{});
    check(env, state.get("hangar_doors_open") < 0.5, "hangar stays closed without boarding", .{});

    _ = try protocol_mod.activateControl(&bay, bay.findControlIdx("board_skiff").?, &state);
    check(env, state.get("skiff_boarded") >= 0.5, "boarding sets skiff_boarded", .{});
    _ = try protocol_mod.activateControl(&pit, hangar, &state);
    check(env, state.get("hangar_doors_open") < 0.5, "hangar stays shut until the bay is sealed and clear", .{});

    const seal = pit.findControlIdx("seal_station").?;
    _ = try protocol_mod.activateControl(&pit, seal, &state);
    check(env, state.get("station_sealed") >= 0.5, "pilot can seal the station doors from the dash", .{});
    _ = try protocol_mod.activateControl(&pit, hangar, &state);
    check(env, state.get("hangar_doors_open") < 0.5, "hangar stays shut while the bay still has air", .{});

    var pressure: f32 = 1.0;
    var ticks: usize = 0;
    while (ticks < 40) : (ticks += 1) {
        pressure = vehicle.stepBayPressure(pressure, true, false, 0.2);
    }
    check(env, vehicle.bayIsClear(pressure), "sealed bay depressurizes", .{});
    check(env, !vehicle.mayDisembark(pressure, true, false), "cannot disembark into vacuum", .{});
    try state.set("bay_clear", 1.0);
    _ = try protocol_mod.activateControl(&pit, hangar, &state);
    check(env, state.get("hangar_doors_open") >= 0.5, "hangar opens after seal and vacuum", .{});
    const launch = bay.findControlIdx("launch_to_space").?;
    check(env, !state.isSatisfied(bay.controls[launch].requires), "cannot launch while the fuel line is connected", .{});
    const seated_pull = try protocol_mod.activateControl(&bay, bay.findControlIdx("fuel_line_coupling").?, &state);
    switch (seated_pull) {
        .activated_tech => |at| check(env, !at.state_changed, "fuel line cannot be pulled while seated", .{}),
        else => check(env, false, "fuel line cannot be pulled while seated", .{}),
    }
    check(env, vehicle.fuelLineConnected(&state), "line stays on the port while seated", .{});
    try state.set(vehicle.FUEL_LINE_VAR, 0.0);
    check(env, state.isSatisfied(bay.controls[launch].requires), "launch unlocks once the fuel line is off", .{});
    try state.set(vehicle.FUEL_LINE_VAR, 1.0);
    check(env, !vehicle.mayDisembark(0.0, true, true), "cannot disembark with the exterior open", .{});

    vehicle.topOffFuel(&state);
    check(env, state.get(vehicle.FUEL_VAR) >= 0.99, "fuel top-off works", .{});

    var pit_comp = try evaluator.compileWorkspace(gpa, &pit);
    defer pit_comp.deinit();
    if (!env.renderer.uploadWorkspaceMesh(pit_comp.vertices, pit_comp.indices)) return error.UploadFailed;
    check(env, pit.findControlIdx("hail_qtp_cockpit") != null, "cockpit has tightbeam QTP radio switch", .{});
    try state.setRuntime("skiff_speed_norm", 0.42, true);
    try state.setRuntime("skiff_throttle", 0.55, true);
    try state.setRuntime("skiff_reverse", 0.0, true);
    try state.setRuntime("skiff_third_person", 0.0, true);
    try state.setRuntime("skiff_pitch_deg", -8.0, true);
    try state.setRuntime("skiff_roll_deg", 14.0, true);
    try state.setRuntime("skiff_beacon_x", 0.18, true);
    try state.setRuntime("skiff_beacon_y", -0.10, true);
    var pit_cam = lib.Camera{};
    pit_cam.setFromSpec(pit.camera, true);
    try shot(env, "72_skiff_cockpit", &pit, &pit_comp, &pit_cam, &state, 2.0, null, 0.02);

    // Verify Tau-9 Space dual-loads Cargo Bay 02 + DEEP-89 Station Exterior LOD + Medium Quincy LOD
    var space = try lift.loadScene(env, "workspaces/tau9_space.dfs");
    defer space.deinit();
    check(env, space.camera.far > 1000.0, "space scene has large far plane", .{});
    check(env, space.camera.mode == .vehicle, "space scene uses vehicle camera", .{});
    check(env, space.findAddon("cargo_bay02") != null, "space mounts cargo_bay02 at origin", .{});
    check(env, space.findAddon("deep89_lod") != null, "space mounts deep89_lod station exterior", .{});
    check(env, space.findAddon("quincy_med") != null, "space mounts quincy_med distant city", .{});

    var space_comp = try evaluator.compileWorkspace(gpa, &space);
    defer space_comp.deinit();

    var space_links = addon.LinkSet.init(gpa);
    defer space_links.deinit();
    space_links.reset(env.io, &space, "workspaces/tau9_space.dfs", &state);
    try state.setRuntime("skiff_boarded", 1.0, true);
    try state.setEx("hangar_doors_open", 1.0, true);
    try state.setEx("station_sealed", 1.0, true);
    try state.setRuntime("bay_pressure", 0.0, true);
    try state.setRuntime("bay_clear", 1.0, true);

    var sframes: usize = 0;
    while (sframes < 120) : (sframes += 1) {
        state.step(0.05);
        _ = space_links.step(env.io, 0.05, &space, &space_comp, &state);
    }
    check(env, space_links.stageOf("cargo_bay02") == .ready, "cargo_bay02 stitched in tau9_space", .{});
    check(env, space_links.stageOf("deep89_lod") == .ready, "deep89_lod stitched in tau9_space", .{});
    check(env, space_links.stageOf("quincy_med") == .ready, "quincy_med stitched in tau9_space", .{});

    // Verify reverse-detent thrusters on Camera (`hold Q` pauses at 0 then engages reverse)
    var fly_cam = lib.Camera{};
    fly_cam.setFromSpec(space.camera, true);
    fly_cam.throttle = 0.15;
    const rev_in = lib.CameraInput{ .move_up = -1.0, .fly_speed = 28.0, .has_fuel = true };
    var rf: usize = 0;
    while (rf < 75) : (rf += 1) fly_cam.update(&rev_in, 1.0 / 60.0);
    check(env, fly_cam.throttle < -0.18 and fly_cam.airspeed < -1.5, "holding Q engages reverse thrusters (thr={d:.2}, spd={d:.2})", .{ fly_cam.throttle, fly_cam.airspeed });

    // Verify RCS rotational physics: plumes & valve snap ignite BEFORE moving ship, carry momentum, and silent in 3rd-person vacuum
    fly_cam.setFromSpec(space.camera, true);
    const p0 = fly_cam.attitude().pitch_deg;
    fly_cam.update(&.{ .move_fwd = 1.0, .fly_speed = 28.0, .has_fuel = true }, 1.0 / 60.0);
    check(env, fly_cam.rcs_pitch_dn > 0.30 and fly_cam.rcs_valve_pop > 0.8 and @abs(fly_cam.attitude().pitch_deg - p0) < 0.05, "RCS thrusters ignite & pop before moving hull", .{});
    check(env, vehicle.thrusterAudioGain(false, 0.0) > 0.99 and vehicle.thrusterAudioGain(true, 0.0) == 0.0, "thruster audio conducts in 1st person and is silent in 3rd-person vacuum", .{});

    // Render 1st-person cockpit egress + 3rd-person chaser views (looking back at DEEP-89 LOD and ahead at Quincy Med LOD)
    if (space_links.composite) |*scomp| {
        check(env, env.renderer.uploadWorkspaceMesh(scomp.compiled.vertices, scomp.compiled.indices), "upload tau9_space composite", .{});
        check(env, env.renderer.uploadPitMesh(pit_comp.vertices, pit_comp.indices), "upload flying pit mesh", .{});

        var pit_frame = evaluator.FrameState.init(gpa);
        defer pit_frame.deinit();

        // 73: 1st-person cockpit emerging from Cargo Bay 02 toward Quincy's Trading Post (with forward RCS vernier firing!)
        fly_cam.enterVehicleSeamless(
            space.camera,
            lib.math.Vec3.init(0.0, 1.45, -15.5),
            lib.math.Vec3.init(0.24, -0.10, -0.965).normalize(),
            lib.math.Vec3.init(0.97, 0.0, 0.24).normalize(),
            lib.math.Vec3.init(0.024, 0.995, -0.097).normalize(),
        );
        fly_cam.throttle = 0.68;
        fly_cam.airspeed = 19.0;
        try state.setRuntime("skiff_third_person", 0.0, true);
        try state.setRuntime("skiff_throttle", 0.68, true);
        try state.setRuntime("skiff_main_jet", 0.72, true);
        try state.setRuntime("skiff_rcs_pitch_dn", 0.75, true);
        try state.setRuntime("skiff_rcs_roll_r", 0.45, true);
        try state.setRuntime("skiff_speed_norm", 0.40, true);
        try state.setRuntime("skiff_reverse", 0.0, true);
        try state.setRuntime("skiff_beacon_x", 0.02, true);
        try state.setRuntime("skiff_beacon_y", 0.01, true);
        try renderSkiffCompositeShot(env, "73_skiff_cockpit_tau9_egress", &scomp.scene, &scomp.compiled, &pit, &pit_comp, &pit_frame, &fly_cam, fly_cam.vehicleBasis(), &state, 3.0, 0.015);

        // 74: 3rd-person chaser view looking back at DEEP-89 Deck B exterior LOD + open Cargo Bay 02 + firing RCS jets!
        fly_cam.enterVehicleSeamless(
            space.camera,
            lib.math.Vec3.init(8.0, 3.2, -38.0),
            lib.math.Vec3.init(-0.20, -0.06, 0.978).normalize(),
            lib.math.Vec3.init(-0.98, 0.01, -0.20).normalize(),
            lib.math.Vec3.init(0.0, 0.998, 0.06).normalize(),
        );
        fly_cam.chase_dist = 6.2;
        try state.setRuntime("skiff_third_person", 1.0, true);
        try state.setRuntime("skiff_rcs_pitch_up", 0.65, true);
        try state.setRuntime("skiff_rcs_pitch_dn", 0.0, true);
        try state.setRuntime("skiff_rcs_roll_r", 0.80, true);
        try renderSkiffCompositeShot(env, "74_skiff_chase_deep89_lod", &scomp.scene, &scomp.compiled, &pit, &pit_comp, &pit_frame, &fly_cam, fly_cam.vehicleChaseBasis(16.0), &state, 3.6, 0.015);

        // 75: 3rd-person chaser view approaching Quincy's medium-density city & plasma dome
        fly_cam.enterVehicleSeamless(
            space.camera,
            lib.math.Vec3.init(108.0, 22.0, -278.0),
            lib.math.Vec3.init(0.11, -0.16, -0.98).normalize(),
            lib.math.Vec3.init(0.99, 0.08, 0.10).normalize(),
            lib.math.Vec3.init(-0.06, 0.98, -0.17).normalize(),
        );
        try state.setRuntime("skiff_rcs_pitch_up", 0.0, true);
        try state.setRuntime("skiff_rcs_roll_r", 0.0, true);
        try state.setEx("qtp_clearance", 1.0, true);
        try renderSkiffCompositeShot(env, "75_skiff_chase_quincy_med", &scomp.scene, &scomp.compiled, &pit, &pit_comp, &pit_frame, &fly_cam, fly_cam.vehicleChaseBasis(16.0), &state, 4.2, 0.015);

        // 76 & 77: Emergency Fuel Drone delivery cutscene on Quincy (exterior coupling + cockpit gauge climb!)
        var qhub = try lift.loadScene(env, "workspaces/quincy_hub.dfs");
        defer qhub.deinit();
        var qhub_comp = try evaluator.compileWorkspace(gpa, &qhub);
        defer qhub_comp.deinit();
        var drone_sc = try lift.loadScene(env, "workspaces/fuel_drone.dfs");
        defer drone_sc.deinit();
        var drone_comp = try evaluator.compileWorkspace(gpa, &drone_sc);
        defer drone_comp.deinit();

        check(env, env.renderer.uploadWorkspaceMesh(qhub_comp.vertices, qhub_comp.indices), "upload quincy_hub for fuel drone cutscene", .{});
        check(env, env.renderer.uploadDroneMesh(drone_comp.vertices, drone_comp.indices), "upload fuel_drone.dfs mesh", .{});

        var drone_frame = evaluator.FrameState.init(gpa);
        defer drone_frame.deinit();

        const off_apron_mount = lib.avatar.cockpitMatrix(
            lib.math.Vec3.init(18.0, 0.0, 16.0),
            lib.math.Vec3.init(1.0, 0.0, 0.0),
            lib.math.Vec3.init(0.0, 1.0, 0.0),
            lib.math.Vec3.init(0.0, 0.0, -1.0),
        );
        var cs = lib.fuel_drone.FuelDroneCutscene{};
        cs.start(off_apron_mount, 0.0, 0.35, 45.0, true);

        const lw: f32 = @floatFromInt(env.w);
        const lh: f32 = @floatFromInt(env.h);

        // Shot 76: Exterior close-up at t=5.3s (umbilical locked + glowing deuterium flow pulses!)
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
        try env.frame.evaluateWithState(&qhub, &qhub_comp, env.atlas, cam_ext, 5.3, &state);
        try state.setRuntime("skiff_cabin_hide", 1.0, true);
        try state.setRuntime("skiff_third_person", 1.0, true);
        try pit_frame.evaluateWithState(&pit, &pit_comp, env.atlas, cam_ext, 5.3, &state);
        for (pit_frame.node_gpus.items) |*node| {
            const local = lib.math.Mat4{ .cols = .{ node.col0, node.col1, node.col2, node.col3 } };
            node.* = evaluator.NodeGpu.fromMat4(cs.skiff_mount.mul(local));
        }
        for (pit_frame.world_quads.items) |quad| {
            if (env.frame.world_quads.items.len >= 16000) break;
            try env.frame.world_quads.append(env.gpa, transformQuad(quad, cs.skiff_mount));
        }
        try drone_frame.evaluateWithState(&drone_sc, &drone_comp, env.atlas, cam_ext, 5.3, &state);
        const dm_ext = cs.droneWorldMount();
        for (drone_frame.node_gpus.items) |*node| {
            const local = lib.math.Mat4{ .cols = .{ node.col0, node.col1, node.col2, node.col3 } };
            node.* = evaluator.NodeGpu.fromMat4(dm_ext.mul(local));
        }
        for (drone_frame.world_quads.items) |quad| {
            if (env.frame.world_quads.items.len >= 16000) break;
            try env.frame.world_quads.append(env.gpa, transformQuad(quad, dm_ext));
        }
        env.renderer.render(
            lib.bench.df_headless_fbo(env.hctx),
            env.w,
            env.h,
            lw,
            lh,
            cam_ext,
            &qhub.environment,
            env.frame,
            .{
                .pit_nodes = pit_frame.node_gpus.items,
                .pit_mats = pit_frame.mat_gpus.items,
                .drone_nodes = drone_frame.node_gpus.items,
                .drone_mats = drone_frame.mat_gpus.items,
            },
            5.3,
            &.{},
        );
        lib.bench.df_headless_gl_finish();
        var luma_ext: f32 = 0.0;
        const ok_ext = lib.bench.df_headless_save_png(env.hctx, "tests/out/76_skiff_fuel_drone_connect.png", &luma_ext);
        check(env, ok_ext and luma_ext >= 0.015, "76_skiff_fuel_drone_connect -> tests/out/76_skiff_fuel_drone_connect.png (luma={d:.3})", .{luma_ext});

        // Shot 77: Cockpit fuel gauge close-up at t=7.4s (FUEL needle climbing while drone pumps outside port canopy!)
        _ = cs.step(2.1);
        const ap_pit = cs.animParams();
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
        try env.frame.evaluateWithState(&qhub, &qhub_comp, env.atlas, cam_pit, 7.4, &state);
        try state.setRuntime("skiff_cabin_hide", 1.0, true);
        try state.setRuntime("skiff_third_person", 0.0, true);
        try pit_frame.evaluateWithState(&pit, &pit_comp, env.atlas, cam_pit, 7.4, &state);
        for (pit_frame.node_gpus.items) |*node| {
            const local = lib.math.Mat4{ .cols = .{ node.col0, node.col1, node.col2, node.col3 } };
            node.* = evaluator.NodeGpu.fromMat4(cs.skiff_mount.mul(local));
        }
        for (pit_frame.world_quads.items) |quad| {
            if (env.frame.world_quads.items.len >= 16000) break;
            try env.frame.world_quads.append(env.gpa, transformQuad(quad, cs.skiff_mount));
        }
        try drone_frame.evaluateWithState(&drone_sc, &drone_comp, env.atlas, cam_pit, 7.4, &state);
        const dm_pit = cs.droneWorldMount();
        for (drone_frame.node_gpus.items) |*node| {
            const local = lib.math.Mat4{ .cols = .{ node.col0, node.col1, node.col2, node.col3 } };
            node.* = evaluator.NodeGpu.fromMat4(dm_pit.mul(local));
        }
        for (drone_frame.world_quads.items) |quad| {
            if (env.frame.world_quads.items.len >= 16000) break;
            try env.frame.world_quads.append(env.gpa, transformQuad(quad, dm_pit));
        }
        env.renderer.render(
            lib.bench.df_headless_fbo(env.hctx),
            env.w,
            env.h,
            lw,
            lh,
            cam_pit,
            &qhub.environment,
            env.frame,
            .{
                .pit_nodes = pit_frame.node_gpus.items,
                .pit_mats = pit_frame.mat_gpus.items,
                .drone_nodes = drone_frame.node_gpus.items,
                .drone_mats = drone_frame.mat_gpus.items,
            },
            7.4,
            &.{},
        );
        lib.bench.df_headless_gl_finish();
        var luma_pit: f32 = 0.0;
        const ok_pit = lib.bench.df_headless_save_png(env.hctx, "tests/out/77_skiff_fuel_drone_gauge.png", &luma_pit);
        check(env, ok_pit and luma_pit >= 0.015, "77_skiff_fuel_drone_gauge -> tests/out/77_skiff_fuel_drone_gauge.png (luma={d:.3})", .{luma_pit});
        try state.setRuntime("skiff_cutscene_hide", 0.0, true);
        try state.setRuntime("drone_refuel_active", 0.0, true);
    }
}

fn transformQuad(q: evaluator.WorldQuad, mount: lib.math.Mat4) evaluator.WorldQuad {
    var out = q;
    const c = mount.transformPoint(lib.math.Vec3.init(q.center_kind.x, q.center_kind.y, q.center_kind.z));
    out.center_kind.x = c.x;
    out.center_kind.y = c.y;
    out.center_kind.z = c.z;
    const u = mount.transformDir(lib.math.Vec3.init(q.axis_u.x, q.axis_u.y, q.axis_u.z));
    const v = mount.transformDir(lib.math.Vec3.init(q.axis_v.x, q.axis_v.y, q.axis_v.z));
    out.axis_u.x = u.x;
    out.axis_u.y = u.y;
    out.axis_u.z = u.z;
    out.axis_v.x = v.x;
    out.axis_v.y = v.y;
    out.axis_v.z = v.z;
    return out;
}

fn renderSkiffCompositeShot(
    env: Env,
    name: []const u8,
    sc: *const lib.model.Scene,
    comp: *const evaluator.CompiledWorkspace,
    pit_sc: *const lib.model.Scene,
    pit_comp: *const evaluator.CompiledWorkspace,
    pit_frame: *evaluator.FrameState,
    cam: *const lib.Camera,
    basis: lib.CameraBasis,
    state: *lib.state.StateStore,
    t: f32,
    min_luma: f32,
) !void {
    const lw: f32 = @floatFromInt(env.w);
    const lh: f32 = @floatFromInt(env.h);
    env.ui.beginFrame(lw, lh);
    env.ui.endFrame();

    try state.setRuntime("skiff_cabin_hide", 0.0, true);
    try env.frame.evaluateWithState(sc, comp, env.atlas, basis, t, state);

    try state.setRuntime("skiff_cabin_hide", 1.0, true);
    try pit_frame.evaluateWithState(pit_sc, pit_comp, env.atlas, basis, t, state);
    const mount = lib.avatar.cockpitMount(cam.fly_ctrl.pos, cam.hull_right, cam.hull_up, cam.hull_fwd);
    for (pit_frame.node_gpus.items) |*node| {
        const local = lib.math.Mat4{ .cols = .{ node.col0, node.col1, node.col2, node.col3 } };
        node.* = evaluator.NodeGpu.fromMat4(mount.mul(local));
    }
    for (pit_frame.world_quads.items) |quad| {
        if (env.frame.world_quads.items.len >= 16000) break;
        try env.frame.world_quads.append(env.gpa, transformQuad(quad, mount));
    }

    const cfg = lib.RenderConfig{
        .pit_nodes = pit_frame.node_gpus.items,
        .pit_mats = pit_frame.mat_gpus.items,
    };
    env.renderer.render(
        lib.bench.df_headless_fbo(env.hctx),
        env.w,
        env.h,
        lw,
        lh,
        basis,
        &sc.environment,
        env.frame,
        cfg,
        t,
        env.ui.dl.prims.items,
    );
    lib.bench.df_headless_gl_finish();

    var out_buf: [256]u8 = undefined;
    const out_s = std.fmt.bufPrint(out_buf[0 .. out_buf.len - 1], "tests/out/{s}.png", .{name}) catch unreachable;
    out_buf[out_s.len] = 0;
    var mean_luma: f32 = 0;
    const saved = lib.bench.df_headless_save_png(env.hctx, out_buf[0..out_s.len :0].ptr, &mean_luma);
    check(env, saved and mean_luma >= min_luma and mean_luma <= 0.92, "{s} -> {s} (luma={d:.3}, quads={d})", .{ name, out_s, mean_luma, env.frame.world_quads.items.len });
}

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
    check(env, !vehicle.mayDisembark(0.0, true, true), "cannot disembark with the exterior open", .{});

    vehicle.topOffFuel(&state);
    check(env, state.get(vehicle.FUEL_VAR) >= 0.99, "fuel top-off works", .{});

    var pit_comp = try evaluator.compileWorkspace(gpa, &pit);
    defer pit_comp.deinit();
    if (!env.renderer.uploadWorkspaceMesh(pit_comp.vertices, pit_comp.indices)) return error.UploadFailed;
    try state.setRuntime("skiff_speed_norm", 0.42, true);
    try state.setRuntime("skiff_throttle", 0.55, true);
    try state.setRuntime("skiff_pitch_deg", -8.0, true);
    try state.setRuntime("skiff_roll_deg", 14.0, true);
    try state.setRuntime("skiff_beacon_x", 0.55, true);
    try state.setRuntime("skiff_beacon_y", 0.84, true);
    var pit_cam = lib.Camera{};
    pit_cam.setFromSpec(pit.camera, true);
    try shot(env, "72_skiff_cockpit", &pit, &pit_comp, &pit_cam, &state, 2.0, null, 0.02);

    var space = try lift.loadScene(env, "workspaces/tau9_space.dfs");
    defer space.deinit();
    check(env, space.camera.far > 1000.0, "space scene has large far plane", .{});
    check(env, space.camera.mode == .vehicle, "space scene uses vehicle camera", .{});
}

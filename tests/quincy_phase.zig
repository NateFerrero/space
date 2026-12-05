//! Smoke phase: Quincy hub parse, tile streamer 3×3, fuel commerce, clearance.

const std = @import("std");
const lib = @import("space_lib");
const lift = @import("lift_phase.zig");
const m = lib.math;
const addon = lib.addon;
const vehicle = lib.vehicle;
const tiles = lib.tiles;

const Env = lift.Env;
const check = lift.check;

pub fn run(env: Env) !void {
    const gpa = env.gpa;

    var hub = try lift.loadScene(env, "workspaces/quincy_hub.dfs");
    defer hub.deinit();
    check(env, hub.tile_grid != null, "quincy hub declares tile_grid", .{});
    check(env, hub.findControlIdx("use_fuel_kiosk") != null, "fuel kiosk control exists", .{});
    check(env, hub.findControlIdx("launch_to_space") != null, "apron launch exists", .{});

    const plaque_ok = blk: {
        for (hub.nodes) |n| {
            if (std.mem.eql(u8, n.name, "quincy_renn_plaque")) break :blk true;
        }
        break :blk false;
    };
    check(env, plaque_ok, "Quincy Renn honor plaque present", .{});

    var tile = try lift.loadScene(env, "workspaces/quincy-0-0.dfs");
    defer tile.deinit();
    check(env, tile.camera.far >= 400.0, "apron tile far plane", .{});

    var state = lib.state.StateStore.init(gpa);
    defer state.deinit();
    vehicle.seedEconomy(&state);

    var links = addon.LinkSet.init(gpa);
    defer links.deinit();
    links.reset(env.io, &hub, "workspaces/quincy_hub.dfs", &state);

    var streamer = tiles.TileStreamer.init(gpa);
    const grid = hub.tile_grid.?;
    streamer.update(env.io, &links, &state, grid, "workspaces/quincy_hub.dfs", m.Vec3.init(0, 1.5, 0));

    var any_tile = false;
    for (streamer.active) |slot| {
        if (slot != null) any_tile = true;
    }
    check(env, any_tile, "tile streamer registered centre ring", .{});

    // Step loads
    var hub_comp = try lib.evaluator.compileWorkspace(gpa, &hub);
    defer hub_comp.deinit();
    var frames: usize = 0;
    var ready_n: usize = 0;
    while (frames < 500) : (frames += 1) {
        _ = links.step(env.io, 0.05, &hub, &hub_comp, &state);
        ready_n = 0;
        for (links.links.items) |*l| {
            if (l.stage == .ready) ready_n += 1;
        }
        if (ready_n >= 1) break;
    }
    check(env, ready_n >= 1, "at least one city tile became ready (got {d})", .{ready_n});

    check(env, vehicle.buyFuelPack(&state, 0.25, 35.0), "can buy 25% fuel", .{});
    vehicle.setClearance(&state, true);
    check(env, vehicle.hasClearance(&state), "clearance granted", .{});

    var far = try lift.loadScene(env, "workspaces/quincy_lod_far.dfs");
    defer far.deinit();
    check(env, far.remotes.len == 0, "far lod is a prop scene", .{});

    var corridor = try lift.loadScene(env, "workspaces/corridor.dfs");
    defer corridor.deinit();
    check(env, corridor.remotes.len >= 1, "corridor declares quincy remote", .{});
}

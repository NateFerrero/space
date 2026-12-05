//! Mini-cargo skiff flight helpers: fuel burn, softlock tow, docking checks.

const std = @import("std");
const m = @import("math.zig");
const state_mod = @import("scene/state.zig");

pub const FUEL_VAR = "skiff_fuel";
pub const CREDITS_VAR = "credits";
pub const BOARDED_VAR = "skiff_boarded";
pub const CLEARANCE_VAR = "qtp_clearance";
pub const TOW_USED_VAR = "qtp_tow_used";

pub const START_FUEL: f32 = 0.55;
pub const START_CREDITS: f32 = 120.0;
/// Fuel burned per second at full throttle.
pub const BURN_RATE: f32 = 0.018;
/// Coast warning below this.
pub const LOW_FUEL: f32 = 0.12;

pub fn seedEconomy(state: *state_mod.StateStore) void {
    state.seedDefault(FUEL_VAR, START_FUEL) catch {};
    state.seedDefault(CREDITS_VAR, START_CREDITS) catch {};
    state.seedDefault(BOARDED_VAR, 0.0) catch {};
    state.seedDefault(CLEARANCE_VAR, 0.0) catch {};
    state.seedDefault(TOW_USED_VAR, 0.0) catch {};
}

/// Burn fuel proportional to thrust input magnitude. Returns remaining fuel.
pub fn burnFuel(state: *state_mod.StateStore, thrust: f32, dt: f32) f32 {
    const t = m.clamp(thrust, 0.0, 1.0);
    if (t < 0.02) return state.getOrDefault(FUEL_VAR, START_FUEL);
    var fuel = state.getOrDefault(FUEL_VAR, START_FUEL);
    fuel = @max(fuel - BURN_RATE * t * dt, 0.0);
    state.setEx(FUEL_VAR, fuel, true) catch {};
    return fuel;
}

pub fn topOffFuel(state: *state_mod.StateStore) void {
    state.setEx(FUEL_VAR, 1.0, true) catch {};
}

pub fn buyFuelPack(state: *state_mod.StateStore, amount: f32, cost: f32) bool {
    var credits = state.getOrDefault(CREDITS_VAR, 0.0);
    if (credits < cost) return false;
    credits -= cost;
    var fuel = state.getOrDefault(FUEL_VAR, 0.0);
    fuel = @min(fuel + amount, 1.0);
    state.setEx(CREDITS_VAR, credits, true) catch {};
    state.setEx(FUEL_VAR, fuel, true) catch {};
    return true;
}

/// One-shot tow back toward DEEP-89: 15% fuel, heavy credit cost.
pub fn offerTow(state: *state_mod.StateStore) bool {
    if (state.get(TOW_USED_VAR) >= 0.5) return false;
    if (state.getOrDefault(FUEL_VAR, 1.0) > 0.02) return false;
    var credits = state.getOrDefault(CREDITS_VAR, 0.0);
    credits = @max(credits - 80.0, 0.0);
    state.setEx(CREDITS_VAR, credits, true) catch {};
    state.setEx(FUEL_VAR, 0.15, true) catch {};
    state.setEx(TOW_USED_VAR, 1.0, true) catch {};
    return true;
}

pub fn setClearance(state: *state_mod.StateStore, on: bool) void {
    state.setEx(CLEARANCE_VAR, if (on) 1.0 else 0.0, true) catch {};
}

pub fn hasClearance(state: *const state_mod.StateStore) bool {
    return state.get(CLEARANCE_VAR) >= 0.5;
}

/// Cargo-bay air pressure. Sealing dumps the bay; opening the station doors fills it.
/// An open exterior holds vacuum.
pub fn stepBayPressure(pressure: f32, sealed: bool, exterior_open: bool, dt: f32) f32 {
    var p = pressure;
    if (exterior_open) {
        p -= dt * 1.8;
    } else if (sealed) {
        p -= dt * 0.22;
    } else {
        p += dt * 0.32;
    }
    return m.clamp(p, 0.0, 1.0);
}

pub fn bayIsClear(pressure: f32) bool {
    return pressure < 0.08;
}

/// Climbing out is only safe in a pressurized bay with both doors shut.
pub fn mayDisembark(pressure: f32, station_sealed: bool, exterior_open: bool) bool {
    return pressure >= 0.85 and !station_sealed and !exterior_open;
}

test "bay depressurizes only while sealed and blocks disembark" {
    var p: f32 = 1.0;
    var i: usize = 0;
    while (i < 30) : (i += 1) p = stepBayPressure(p, true, false, 0.2);
    try std.testing.expect(bayIsClear(p));
    try std.testing.expect(!mayDisembark(p, true, false));
    i = 0;
    while (i < 20) : (i += 1) p = stepBayPressure(p, false, false, 0.2);
    try std.testing.expect(p > 0.85);
    try std.testing.expect(mayDisembark(p, false, false));
    try std.testing.expect(!mayDisembark(p, false, true));
}

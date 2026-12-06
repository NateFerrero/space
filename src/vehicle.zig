//! Mini-cargo skiff flight helpers: fuel burn, softlock tow, docking checks.

const std = @import("std");
const m = @import("math.zig");
const state_mod = @import("scene/state.zig");

pub const FUEL_VAR = "skiff_fuel";
/// 1 while the bay umbilical is plugged into the skiff port. Flight stays locked.
pub const FUEL_LINE_VAR = "fuel_line";
pub const CREDITS_VAR = "credits";
pub const BOARDED_VAR = "skiff_boarded";
pub const CLEARANCE_VAR = "qtp_clearance";
pub const TOW_USED_VAR = "qtp_tow_used";
pub const TOW_PROVIDER_VAR = "qtp_tow_provider";
pub const CHECKPOINT_KIND_VAR = "skiff_checkpoint_kind";
pub const CHECKPOINT_X_VAR = "skiff_checkpoint_x";
pub const CHECKPOINT_Y_VAR = "skiff_checkpoint_y";
pub const CHECKPOINT_Z_VAR = "skiff_checkpoint_z";
pub const CHECKPOINT_YAW_VAR = "skiff_checkpoint_yaw";
pub const CHECKPOINT_FUEL_VAR = "skiff_checkpoint_fuel";

pub const START_FUEL: f32 = 0.55;
pub const START_CREDITS: f32 = 120.0;
/// Fuel burned per second at full throttle.
pub const BURN_RATE: f32 = 0.018;
/// Coast warning below this.
pub const LOW_FUEL: f32 = 0.12;
pub const SAFE_LANDING_SPEED: f32 = 3.0;
pub const SKIFF_DESTROY_SPEED: f32 = SAFE_LANDING_SPEED * 20.0;
pub const MAX_HULL_DAMAGE: f32 = 100.0;

/// Impacts above a reasonable touchdown speed damage the hull; repeated hard bounces accumulate.
pub fn impactDamage(impact_speed: f32) f32 {
    if (impact_speed <= SAFE_LANDING_SPEED) return 0.0;
    const t = m.clamp(
        (impact_speed - SAFE_LANDING_SPEED) / (SKIFF_DESTROY_SPEED - SAFE_LANDING_SPEED),
        0.0,
        1.0,
    );
    return 4.0 + 96.0 * t * t;
}

pub fn accumulateImpactDamage(current: f32, impact_speed: f32) f32 {
    return m.clamp(current + impactDamage(impact_speed), 0.0, MAX_HULL_DAMAGE);
}

pub fn impactDestroys(impact_speed: f32, damage: f32) bool {
    return impact_speed >= SKIFF_DESTROY_SPEED or damage >= MAX_HULL_DAMAGE;
}

/// Blast energy combines speed at the fatal impact with fuel still in the tanks.
pub fn explosionEnergy(impact_speed: f32, fuel: f32, damage: f32) f32 {
    const fuel_factor = 0.25 + 0.75 * m.clamp(fuel, 0.0, 1.0);
    const speed_ratio = m.clamp(impact_speed / SKIFF_DESTROY_SPEED, 0.0, 1.5);
    const damage_ratio = m.clamp(damage / MAX_HULL_DAMAGE, 0.0, 1.0);
    return m.clamp(0.15 + speed_ratio * speed_ratio * fuel_factor + 0.55 * fuel_factor + 0.30 * damage_ratio, 0.15, 2.4);
}

pub const TowProvider = enum(u8) {
    qtp_rescue = 0,
    orbital_recovery = 1,
    blue_comet = 2,

    pub fn label(self: TowProvider) []const u8 {
        return switch (self) {
            .qtp_rescue => "QTP RESCUE",
            .orbital_recovery => "ORBITAL RECOVERY",
            .blue_comet => "BLUE COMET TOW",
        };
    }

    pub fn shortLabel(self: TowProvider) []const u8 {
        return switch (self) {
            .qtp_rescue => "QTP RESCUE",
            .orbital_recovery => "ORBITAL REC",
            .blue_comet => "BLUE COMET",
        };
    }

    pub fn cost(self: TowProvider) f32 {
        return switch (self) {
            .qtp_rescue => 80.0,
            .orbital_recovery => 110.0,
            .blue_comet => 145.0,
        };
    }
};

pub const DroneFuelTier = enum(u8) {
    emergency_reserve = 0,
    full_tank = 1,

    pub fn label(self: DroneFuelTier) []const u8 {
        return switch (self) {
            .emergency_reserve => "EMERGENCY RESERVE (+35%)",
            .full_tank => "FULL TANK TOP-UP",
        };
    }

    pub fn shortLabel(self: DroneFuelTier) []const u8 {
        return switch (self) {
            .emergency_reserve => "DRONE +35% 45CR",
            .full_tank => "DRONE FULL 85CR",
        };
    }

    pub fn cost(self: DroneFuelTier) f32 {
        return switch (self) {
            .emergency_reserve => 45.0,
            .full_tank => 85.0,
        };
    }

    pub fn targetFuel(self: DroneFuelTier, current_fuel: f32) f32 {
        const clamped = m.clamp(current_fuel, 0.0, 1.0);
        return switch (self) {
            .emergency_reserve => @min(clamped + 0.35, 1.0),
            .full_tank => 1.0,
        };
    }
};

pub const DroneFuelCharge = struct {
    start_fuel: f32,
    target_fuel: f32,
    cost: f32,
};

pub fn seedEconomy(state: *state_mod.StateStore) void {
    state.seedDefault(FUEL_VAR, START_FUEL) catch {};
    state.seedDefault(FUEL_LINE_VAR, 1.0) catch {};
    state.seedDefault(CREDITS_VAR, START_CREDITS) catch {};
    state.seedDefault(BOARDED_VAR, 0.0) catch {};
    state.seedDefault(CLEARANCE_VAR, 0.0) catch {};
    state.seedDefault(TOW_USED_VAR, 0.0) catch {};
    state.seedDefault(TOW_PROVIDER_VAR, 0.0) catch {};
    state.seedDefault(CHECKPOINT_KIND_VAR, 0.0) catch {};
    state.seedDefault(CHECKPOINT_X_VAR, 0.0) catch {};
    state.seedDefault(CHECKPOINT_Y_VAR, 0.0) catch {};
    state.seedDefault(CHECKPOINT_Z_VAR, 0.0) catch {};
    state.seedDefault(CHECKPOINT_YAW_VAR, -90.0) catch {};
    state.seedDefault(CHECKPOINT_FUEL_VAR, START_FUEL) catch {};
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

/// Charges credits immediately for a Quincy emergency fuel drone dispatch.
/// Leaves `FUEL_VAR` unchanged so the delivery cutscene can pump fuel smoothly up to `target_fuel`.
pub fn chargeEmergencyFuelDrone(state: *state_mod.StateStore, tier: DroneFuelTier) ?DroneFuelCharge {
    const start_fuel = m.clamp(state.getOrDefault(FUEL_VAR, START_FUEL), 0.0, 1.0);
    if (start_fuel >= 0.99) return null;
    const cost = tier.cost();
    var credits = state.getOrDefault(CREDITS_VAR, 0.0);
    if (credits < cost) return null;
    credits -= cost;
    state.setEx(CREDITS_VAR, credits, true) catch {};
    return .{
        .start_fuel = start_fuel,
        .target_fuel = tier.targetFuel(start_fuel),
        .cost = cost,
    };
}

/// One-shot tow back toward DEEP-89: 15% fuel, provider-specific credit cost.
pub fn offerTowFrom(state: *state_mod.StateStore, provider: TowProvider) bool {
    if (state.get(TOW_USED_VAR) >= 0.5) return false;
    if (state.getOrDefault(FUEL_VAR, 1.0) > 0.02) return false;
    var credits = state.getOrDefault(CREDITS_VAR, 0.0);
    const cost = provider.cost();
    if (credits < cost) return false;
    credits -= cost;
    state.setEx(CREDITS_VAR, credits, true) catch {};
    state.setEx(FUEL_VAR, 0.15, true) catch {};
    state.setEx(TOW_USED_VAR, 1.0, true) catch {};
    state.setEx(TOW_PROVIDER_VAR, @floatFromInt(@intFromEnum(provider) + 1), true) catch {};
    return true;
}

pub fn offerTow(state: *state_mod.StateStore) bool {
    return offerTowFrom(state, .qtp_rescue);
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

/// The umbilical is plugged in. Missing state counts as connected — the ship starts tethered.
pub fn fuelLineConnected(state: *const state_mod.StateStore) bool {
    return state.getOrDefault(FUEL_LINE_VAR, 1.0) >= 0.5;
}

/// Doors may be shut from the console before boarding. The bay only vents once the
/// pilot is aboard with the station sealed, or when the exterior is already open.
pub fn bayVents(sealed: bool, boarded: bool, exterior_open: bool) bool {
    return exterior_open or (sealed and boarded);
}

/// Climbing out is only safe in a pressurized bay with both doors shut.
pub fn mayDisembark(pressure: f32, station_sealed: bool, exterior_open: bool) bool {
    return pressure >= 0.85 and !station_sealed and !exterior_open;
}

/// Acoustic coupling gain (0..1) for skiff thrusters & RCS jets:
/// - In 1st-person cockpit view, sound conducts through the pressurized hull & cabin air (always 1.0).
/// - In 3rd-person external chase view, sound requires external atmospheric pressure (`env_pressure`);
///   in depressurized hangars or open space (`env_pressure == 0`), 3rd-person is completely silent (0.0).
pub fn thrusterAudioGain(third_person: bool, env_pressure: f32) f32 {
    if (!third_person) return 1.0;
    return m.clamp((env_pressure - 0.03) / 0.97, 0.0, 1.0);
}

test "skiff impacts accumulate hull damage and scale the destruction blast" {
    try std.testing.expectEqual(@as(f32, 0.0), impactDamage(SAFE_LANDING_SPEED));
    try std.testing.expect(impactDamage(20.0) > impactDamage(8.0));
    try std.testing.expect(impactDestroys(SKIFF_DESTROY_SPEED, 0.0));
    try std.testing.expect(!impactDestroys(20.0, 0.0));

    var damage: f32 = 0.0;
    for (0..20) |_| damage = accumulateImpactDamage(damage, 20.0);
    try std.testing.expectEqual(MAX_HULL_DAMAGE, damage);
    try std.testing.expect(impactDestroys(20.0, damage));

    const empty_blast = explosionEnergy(SKIFF_DESTROY_SPEED, 0.0, MAX_HULL_DAMAGE);
    const full_blast = explosionEnergy(SKIFF_DESTROY_SPEED, 1.0, MAX_HULL_DAMAGE);
    try std.testing.expect(full_blast > empty_blast);
    try std.testing.expect(explosionEnergy(40.0, 1.0, MAX_HULL_DAMAGE) < full_blast);
}

test "thruster audio conducts in 1st person and falls silent in 3rd-person vacuum" {
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), thrusterAudioGain(false, 0.0), 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), thrusterAudioGain(false, 1.0), 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), thrusterAudioGain(true, 0.0), 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), thrusterAudioGain(true, 0.02), 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), thrusterAudioGain(true, 1.0), 1e-5);
    try std.testing.expect(thrusterAudioGain(true, 0.5) > 0.45 and thrusterAudioGain(true, 0.5) < 0.55);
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
    try std.testing.expect(!bayVents(true, false, false));
    try std.testing.expect(bayVents(true, true, false));
    try std.testing.expect(bayVents(false, false, true));
}

test "chargeEmergencyFuelDrone deducts credits and preserves start fuel for cutscene ramp" {
    const gpa = std.testing.allocator;
    var st = state_mod.StateStore.init(gpa);
    defer st.deinit();
    seedEconomy(&st);

    try st.setEx(FUEL_VAR, 0.0, true);
    try st.setEx(CREDITS_VAR, 120.0, true);

    const c1 = chargeEmergencyFuelDrone(&st, .emergency_reserve) orelse return error.TestUnexpectedResult;
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), c1.start_fuel, 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 0.35), c1.target_fuel, 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 45.0), c1.cost, 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 75.0), st.get(CREDITS_VAR), 1e-5);
    // Fuel stays at start_fuel until the cutscene smoothly pumps it up.
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), st.get(FUEL_VAR), 1e-5);

    // Not enough credits left (75 < 85) for full tank tier
    try std.testing.expect(chargeEmergencyFuelDrone(&st, .full_tank) == null);

    // Top up credits and test full tank tier + full-tank rejection
    try st.setEx(CREDITS_VAR, 100.0, true);
    try st.setEx(FUEL_VAR, 0.35, true);
    const c2 = chargeEmergencyFuelDrone(&st, .full_tank) orelse return error.TestUnexpectedResult;
    try std.testing.expectApproxEqAbs(@as(f32, 0.35), c2.start_fuel, 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), c2.target_fuel, 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 15.0), st.get(CREDITS_VAR), 1e-5);

    try st.setEx(FUEL_VAR, 1.0, true);
    try st.setEx(CREDITS_VAR, 200.0, true);
    try std.testing.expect(chargeEmergencyFuelDrone(&st, .emergency_reserve) == null);
}

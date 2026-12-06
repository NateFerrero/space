//! Renn Heavy Spaceport (16-Dreadnaught double-decker staging warehouse, conveyor sleds,
//! 8 cantilevered edge-of-city robotic launch/catch docks, and crash-threat barricade/rejection)
//! plus Quincy's subterranean maglev subway simulation (`y = -8.0m`).

const std = @import("std");
const m = @import("math.zig");
const cam_mod = @import("camera.zig");
const state_mod = @import("scene/state.zig");

// ============================================================================
// 1. SPACEPORT GEOMETRY & STATE VARS (Quincy Hub local metres; +QUINCY_SPACE_POS in Tau-9)
// ============================================================================

pub const DREAD_BOARDED_VAR = "dreadnaught_boarded";
pub const DREAD_L1_AWAY_VAR = "dread_slot_l1_away";
pub const DREAD_U2_AWAY_VAR = "dread_slot_u2_away";

/// 4 parallel East-West heavy conveyor slipways across Z.
pub const LANE_Z = [4]f32{ -135.0, -45.0, 45.0, 135.0 };

/// 2 stacked heavy decks (keel heights in metres: L1 = 4.0m, U2 = 50.0m).
pub const DECK_KEEL_Y = [2]f32{ 4.0, 50.0 };
/// Dreadnaught Command Bridge eye offset relative to hull origin `(0, 14.8, -18.0)`.
pub const DREAD_SEAT_EYE_LOCAL = m.Vec3.init(0.0, 14.8, -18.0);
/// Skiff seat eye offset relative to hull origin `(0, 1.28, -0.35)`.
pub const SKIFF_SEAT_EYE_LOCAL = m.Vec3.init(0.0, 1.28, -0.35);

/// Warehouse rear staging column X (hull origin) and forward ready column X.
pub const BAY_WEST_X: f32 = 365.0;
pub const BAY_EAST_X: f32 = 515.0;
/// Lateral transfer carriage sits at x=480m, where the ready hull can shunt lanes
/// before its 112m bow enters the x=600m portal/robot-arm envelope.
pub const TRANSFER_X: f32 = 480.0;
/// Warehouse eastern blast portal wall X.
pub const PORTAL_WALL_X: f32 = 600.0;
/// Cantilevered edge-of-city robotic grapple hold X (hull origin).
pub const DOCK_HOLD_X: f32 = 668.0;
/// Robotic arm grapple envelope radius (metres) for a returning Dreadnaught.
pub const DREAD_CATCH_RADIUS: f32 = 30.0;
/// Minimum bow +X alignment dot (`cos(44 deg) ~ 0.72`) required to back a 112m Dreadnaught
/// stern-first into the robotic arms — prevents impossible 180-degree flips in the bay.
pub const DREAD_BACKUP_MIN_FWD_X: f32 = 0.72;
pub const CARTRIDGE_CAPACITY: usize = 16;
pub const DOCK_COUNT: usize = 8;
pub const SCHEDULED_SHIP_SLOT: u8 = 6;
pub const DISPATCH_INTERVAL_SEC: f32 = 150.0;

pub const CartridgeSlot = struct {
    /// Public slot identifier, one-based (`1..16`).
    id: u8,
    /// Robot-arm line on the same deck (`0..7`).
    dock_idx: u8,
    deck: u8,
    lane: u8,
    /// 0 = deep storage, 1 = ready-to-dispatch position.
    column: u8,
    x: f32,
    keel_y: f32,
    lane_z: f32,
    floor_y: f32,
    walkway_z: f32,

    pub fn eye(self: CartridgeSlot) m.Vec3 {
        return m.Vec3.init(self.x + 18.0, self.keel_y + DREAD_SEAT_EYE_LOCAL.y, self.lane_z);
    }
};

/// Two slots feed each slipway: deep storage at x=365m and a ready position at x=515m.
pub fn cartridgeSlot(slot_id: u8) CartridgeSlot {
    const id = @min(@max(slot_id, 1), @as(u8, CARTRIDGE_CAPACITY));
    const zero = id - 1;
    const group = zero / 2;
    const deck: u8 = group / 4;
    const lane: u8 = group % 4;
    const lane_z = LANE_Z[lane];
    return .{
        .id = id,
        .dock_idx = group,
        .deck = deck,
        .lane = lane,
        .column = zero % 2,
        .x = if (zero % 2 == 0) BAY_WEST_X else BAY_EAST_X,
        .keel_y = DECK_KEEL_Y[deck],
        .lane_z = lane_z,
        .floor_y = if (deck == 0) 16.0 else 62.0,
        .walkway_z = lane_z + (if (lane_z < 0.0) @as(f32, 22.0) else @as(f32, -22.0)),
    };
}

pub const DispatchBlock = enum {
    none,
    barricade,
    not_boarded,
    no_clear_dock,
    need_two_clear_docks,
    no_return_slot,
    transfer_busy,
};

const ConveyorStage = enum {
    idle,
    move_blocker_outbound,
    move_blocker_laterally,
    move_blocker_to_arm,
    move_player_outbound,
    move_player_laterally,
    move_player_to_arm,
    move_player_inbound,
    move_player_inbound_laterally,
    move_player_to_cartridge,
};

const BlockerReturnStage = enum {
    idle,
    roll_off_arm,
    lateral_to_cartridge,
    roll_into_slot,
};

pub const ConveyorMode = enum {
    idle,
    /// Carrying boarded ship eastward (`+X`) from warehouse staging bay to edge-of-city robotic arms.
    outbound_to_dock,
    /// Carrying caught/held ship westward (`-X`) from edge-of-city robotic arms back into warehouse bay.
    inbound_to_bay,
};

pub const ApproachAction = enum {
    none,
    /// Grapple sequence has started; the hull is still being stopped and aligned.
    capture_started,
    /// Slow controlled approach has completed the full grappling, braking and alignment sequence.
    auto_caught,
    /// Intentional pilot movement while held -> robotic arms auto-released the vessel!
    auto_released,
    /// Conveyor belt delivered vessel to edge-of-city robotic arms -> held ready for launch!
    conveyor_reached_dock,
    /// Conveyor belt returned vessel inside warehouse staging bay!
    conveyor_parked_in_bay,
    /// Suspected incoming crash triggered full system Barricade + Defense Arms + Repulsor Rejection!
    crash_rejected,
    /// There is no unoccupied robotic arm available to receive the approaching vessel.
    all_docks_busy,
    /// Returning Dreadnaught attempted to enter a bay other than its assigned docking bay.
    wrong_bay_rejected,
    /// Returning Dreadnaught approached nose-first or broadside; must back in stern-first (no 180 in bay).
    nose_in_rejected,
};

pub const DockSpec = struct {
    idx: u8,
    deck: u8, // 0 = Lower L1, 1 = Upper U2
    lane: u8, // 0..3
    keel_y: f32,
    lane_z: f32,

    pub fn bayNumber(self: DockSpec) u8 {
        return self.idx + 1;
    }

    pub fn deckLabel(self: DockSpec) []const u8 {
        return if (self.deck == 0) "L1" else "U2";
    }

    pub fn laneLabel(self: DockSpec) []const u8 {
        return switch (self.lane) {
            0 => "A",
            1 => "B",
            2 => "C",
            else => "D",
        };
    }

    pub fn holdEye(self: DockSpec, craft: cam_mod.CraftClass) m.Vec3 {
        return switch (craft) {
            // Facing +X (yaw = -90 deg, fwd = (+1, 0, 0)): local -Z (`-18.0`) projects `+18.0` along +X!
            .dreadnaught => m.Vec3.init(DOCK_HOLD_X + 18.0, self.keel_y + DREAD_SEAT_EYE_LOCAL.y, self.lane_z),
            .skiff => m.Vec3.init(DOCK_HOLD_X + 0.35, self.keel_y + 2.5 + SKIFF_SEAT_EYE_LOCAL.y, self.lane_z),
        };
    }

    pub fn bayEye(self: DockSpec, craft: cam_mod.CraftClass) m.Vec3 {
        return switch (craft) {
            .dreadnaught => m.Vec3.init(BAY_EAST_X + 18.0, self.keel_y + DREAD_SEAT_EYE_LOCAL.y, self.lane_z),
            .skiff => m.Vec3.init(BAY_EAST_X + 0.35, self.keel_y + 2.5 + SKIFF_SEAT_EYE_LOCAL.y, self.lane_z),
        };
    }
};

pub fn dockSpec(idx: u8) DockSpec {
    const clamped = @min(idx, 7);
    const deck: u8 = clamped / 4;
    const lane: u8 = clamped % 4;
    return .{
        .idx = clamped,
        .deck = deck,
        .lane = lane,
        .keel_y = DECK_KEEL_Y[deck],
        .lane_z = LANE_Z[lane],
    };
}

pub const ApproachSample = struct {
    /// Eye position in Quincy Hub local frame (`p - QUINCY_SPACE_POS` when in `tau9_space.dfs`).
    pos_qtp: m.Vec3,
    fwd: m.Vec3,
    airspeed: f32,
    throttle: f32,
    ang_vel_pitch: f32,
    ang_vel_roll: f32,
    move_fwd: f32,
    move_right: f32,
    move_up: f32,
    boost: bool,
    craft: cam_mod.CraftClass,
};

pub const StepOutcome = struct {
    action: ApproachAction = .none,
    dock_idx: u8 = 0,
    /// Updated eye position in Quincy Hub local frame when locked, riding conveyor, or repelled.
    override_pos_qtp: ?m.Vec3 = null,
    /// Updated forward unit vector when aligned to conveyor/cradle or deflected away.
    override_fwd: ?m.Vec3 = null,
    override_airspeed: ?f32 = null,
    override_throttle: ?f32 = null,
};

pub const SpaceportState = struct {
    /// Currently held dock (`0..7`) when robotic arms or warehouse bay cradle hold the player's ship.
    held_dock: ?u8 = null,
    /// True when parked inside the warehouse staging bay (`BAY_EAST_X`), false when out at `DOCK_HOLD_X`.
    in_warehouse_bay: bool = false,
    /// Source robot-arm line for the current player ship, retained for bridge compatibility.
    active_dread_slot: ?u8 = null,
    /// Current cartridge item identity and its storage location, if parked in the 16-slot rack.
    active_ship_id: ?u8 = null,
    active_cartridge_slot: ?u8 = null,
    home_cartridge_slot: ?u8 = null,
    slot_occupant: [CARTRIDGE_CAPACITY]?u8 = .{
        0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15,
    },
    ship_x: [CARTRIDGE_CAPACITY]f32 = .{
        365, 515, 365, 515, 365, 515, 365, 515,
        365, 515, 365, 515, 365, 515, 365, 515,
    },
    ship_y: [CARTRIDGE_CAPACITY]f32 = .{
        4, 4, 4, 4, 4, 4, 4, 4,
        50, 50, 50, 50, 50, 50, 50, 50,
    },
    ship_z: [CARTRIDGE_CAPACITY]f32 = .{
        -135, -135, -45, -45, 45, 45, 135, 135,
        -135, -135, -45, -45, 45, 45, 135, 135,
    },
    /// Items temporarily staged on an external robot arm while the cartridge reorders a lane.
    temp_dock_ship: [DOCK_COUNT]?u8 = .{
        null, null, null, null, null, null, null, null,
    },
    temp_dock_origin_slot: [DOCK_COUNT]?u8 = .{
        null, null, null, null, null, null, null, null,
    },
    blocker_return_stage: BlockerReturnStage = .idle,
    blocker_return_ship_id: ?u8 = null,
    blocker_return_dock: ?u8 = null,
    blocker_return_slot: ?u8 = null,
    conveyor_mode: ConveyorMode = .idle,
    conveyor_stage: ConveyorStage = .idle,
    dispatch_block: DispatchBlock = .none,
    all_arms_busy_warning: bool = false,
    conveyor_hull_x: f32 = 0.0,
    conveyor_hull_z: f32 = 0.0,
    conveyor_keel_y: f32 = 4.0,
    conveyor_target_dock: ?u8 = null,
    conveyor_target_slot: ?u8 = null,
    blocker_ship_id: ?u8 = null,
    blocker_target_dock: ?u8 = null,
    blocker_origin_slot: ?u8 = null,
    transfer_carriage_active: bool = false,
    transfer_carriage_z: f32 = 0.0,
    transfer_carriage_y: f32 = 1.4,
    /// Seconds of sustained intentional stick deflection while held by robotic arms.
    intent_hold_sec: f32 = 0.0,
    /// Cooldown after auto-release so arms don't re-grab during departure.
    release_grace_sec: f32 = 0.0,
    capture_active: bool = false,
    capture_from_conveyor: bool = false,
    capture_dock_idx: u8 = 0,
    capture_elapsed_sec: f32 = 0.0,
    capture_duration_sec: f32 = 0.0,
    capture_start_pos: m.Vec3 = m.Vec3.zero,
    capture_target_pos: m.Vec3 = m.Vec3.zero,
    capture_start_fwd: m.Vec3 = m.Vec3.init(1.0, 0.0, 0.0),
    capture_start_airspeed: f32 = 0.0,
    capture_start_throttle: f32 = 0.0,

    /// Crash-defense barricade lockdown state.
    barricade_active: bool = false,
    manual_drill: bool = false,
    barricade_anim: f32 = 0.0,
    clear_standoff_sec: f32 = 0.0,

    /// Visual smoothing vars (0..1).
    arm_clamp_anim: f32 = 0.0,
    arm_reach_anim: f32 = 0.0,
    arm_defend_anim: f32 = 0.0,
    belt_phase: f32 = 0.0,
    belt_phase_by_lane: [DOCK_COUNT]f32 = @splat(0.0),
    arm_clamp_by_dock: [DOCK_COUNT]f32 = @splat(0.0),
    arm_reach_by_dock: [DOCK_COUNT]f32 = @splat(0.0),

    /// Automated showcase Dreadnaught cycle on Lower Lane 2 (`dock 2`, `z = +45`).
    ai_cycle_active: bool = false,
    ai_phase_sec: f32 = 0.0,
    ai_x_offset: f32 = 0.0,
    ai_arm_clamp: f32 = 0.0,
    ai_thrust: f32 = 0.0,
    /// Public launch call: TNS Ironclad in ready berth 06 (Lower L1, Lane C).
    next_departure_sec: f32 = DISPATCH_INTERVAL_SEC,

    /// Assigned return bay (`0..7`) when a Dreadnaught is free-flying and returning to Quincy.
    assigned_return_dock: ?u8 = null,
    /// True while actively guiding a free-flying Dreadnaught back to its assigned bay.
    return_guidance_active: bool = false,
    /// Live distance (metres) from Dreadnaught eye to assigned bay's `holdEye`.
    backup_dist_m: f32 = 999.0,
    /// True when Dreadnaught bow points East (`+X`) for stern-first backing (`fwd.x >= DREAD_BACKUP_MIN_FWD_X`).
    backup_aligned: bool = false,
    /// True when Dreadnaught is within `DREAD_CATCH_RADIUS` of its assigned bay.
    backup_in_range: bool = false,
    /// Brief alert timers for console & HUD feedback after landing rejections.
    wrong_bay_alert_sec: f32 = 0.0,
    nose_in_alert_sec: f32 = 0.0,
    last_rejected_bay: ?u8 = null,

    /// Choose and hold a sticky clear docking bay for a returning Dreadnaught.
    pub fn ensureAssignedReturnDock(self: *SpaceportState) ?u8 {
        if (self.assigned_return_dock) |dock_idx| {
            if (dock_idx < DOCK_COUNT and !self.dockBusy(dock_idx)) {
                return dock_idx;
            }
        }
        // 1. Prefer the Dreadnaught's home cartridge lane if its arm is clear and deck has space.
        if (self.home_cartridge_slot) |home_slot_idx| {
            const home = cartridgeSlot(home_slot_idx + 1);
            if (!self.dockBusy(home.dock_idx) and self.findReturnSlot(home.deck) != null) {
                self.assigned_return_dock = home.dock_idx;
                return home.dock_idx;
            }
        }
        // 2. Otherwise prefer the last active dock if clear and its deck has a return slot.
        if (self.active_dread_slot) |active_idx| {
            if (active_idx < DOCK_COUNT and !self.dockBusy(active_idx) and self.findReturnSlot(dockSpec(active_idx).deck) != null) {
                self.assigned_return_dock = active_idx;
                return active_idx;
            }
        }
        // 3. Pick the first clear dock on a deck with an open cartridge return slot.
        for ([_]u8{ 0, 1 }) |deck| {
            if (self.findReturnSlot(deck) != null) {
                if (self.firstFreeDock(deck, null)) |free_idx| {
                    self.assigned_return_dock = free_idx;
                    return free_idx;
                }
            }
        }
        // 4. Fallback: any clear robotic arm.
        for (0..DOCK_COUNT) |i| {
            const idx: u8 = @intCast(i);
            if (!self.dockBusy(idx)) {
                self.assigned_return_dock = idx;
                return idx;
            }
        }
        self.assigned_return_dock = null;
        return null;
    }

    /// Board the item currently occupying a cartridge slot (`slot_id` is one-based, `1..16`).
    pub fn boardCartridgeShip(self: *SpaceportState, slot_id: u8) ?m.Vec3 {
        if (slot_id == 0 or slot_id > CARTRIDGE_CAPACITY) return null;
        if (self.active_ship_id != null or self.held_dock != null or self.ai_cycle_active or self.blocker_return_stage != .idle) return null;
        const slot_idx: usize = slot_id - 1;
        const item_id = self.slot_occupant[slot_idx] orelse return null;
        const slot = cartridgeSlot(slot_id);

        self.slot_occupant[slot_idx] = null;
        self.active_ship_id = item_id;
        self.active_cartridge_slot = @intCast(slot_idx);
        self.home_cartridge_slot = @intCast(slot_idx);
        self.ship_y[item_id] = -450.0;
        self.held_dock = slot.dock_idx;
        self.active_dread_slot = slot.dock_idx;
        self.assigned_return_dock = null;
        self.return_guidance_active = false;
        self.wrong_bay_alert_sec = 0.0;
        self.nose_in_alert_sec = 0.0;
        self.last_rejected_bay = null;
        self.in_warehouse_bay = true;
        self.conveyor_mode = .idle;
        self.conveyor_stage = .idle;
        self.conveyor_hull_x = slot.x;
        self.conveyor_hull_z = slot.lane_z;
        self.conveyor_keel_y = slot.keel_y;
        self.conveyor_target_dock = null;
        self.conveyor_target_slot = null;
        self.blocker_ship_id = null;
        self.blocker_target_dock = null;
        self.blocker_origin_slot = null;
        self.capture_active = false;
        self.capture_from_conveyor = false;
        self.capture_elapsed_sec = 0.0;
        self.capture_duration_sec = 0.0;
        self.dispatch_block = .none;
        self.intent_hold_sec = 0.0;
        self.release_grace_sec = 0.0;
        return slot.eye();
    }

    /// Compatibility entry point: legacy dock controls board the ready-column ship.
    pub fn boardStagedDreadnaught(self: *SpaceportState, slot_dock: u8) m.Vec3 {
        const dock_idx = @min(slot_dock, 7);
        const slot_id = dock_idx * 2 + 2;
        return self.boardCartridgeShip(slot_id) orelse cartridgeSlot(slot_id).eye();
    }

    pub fn disembarkDreadnaught(self: *SpaceportState) ?struct { gantry_eye: m.Vec3, floor_y: f32, yaw_deg: f32 } {
        const slot_id = self.active_cartridge_slot orelse return null;
        if (self.active_ship_id == null or !self.in_warehouse_bay or self.conveyor_mode != .idle) return null;
        const slot = cartridgeSlot(slot_id + 1);
        const ship_id = self.active_ship_id.?;
        if (self.slot_occupant[slot_id] != null) return null;
        self.slot_occupant[slot_id] = ship_id;
        self.ship_x[ship_id] = slot.x;
        self.ship_y[ship_id] = slot.keel_y;
        self.ship_z[ship_id] = slot.lane_z;
        const floor_y = slot.floor_y;
        const gz = slot.walkway_z;
        self.held_dock = null;
        self.in_warehouse_bay = false;
        self.active_dread_slot = null;
        self.active_ship_id = null;
        self.active_cartridge_slot = null;
        self.home_cartridge_slot = null;
        self.assigned_return_dock = null;
        self.return_guidance_active = false;
        self.wrong_bay_alert_sec = 0.0;
        self.nose_in_alert_sec = 0.0;
        self.last_rejected_bay = null;
        self.conveyor_mode = .idle;
        self.conveyor_stage = .idle;
        return .{
            .gantry_eye = m.Vec3.init(slot.x + 18.0, floor_y + 1.58, gz),
            .floor_y = floor_y,
            .yaw_deg = if (slot.lane_z < 0) 180.0 else 0.0,
        };
    }

    pub fn startConveyorOutbound(self: *SpaceportState) bool {
        self.dispatch_block = .none;
        if (self.barricade_active) {
            self.dispatch_block = .barricade;
            return false;
        }
        if (self.held_dock == null or !self.in_warehouse_bay or self.active_ship_id == null) {
            self.dispatch_block = .not_boarded;
            return false;
        }
        if (self.conveyor_mode != .idle or self.conveyor_stage != .idle or self.blocker_return_stage != .idle) {
            self.dispatch_block = .transfer_busy;
            return false;
        }

        const source_slot = self.active_cartridge_slot orelse {
            self.dispatch_block = .not_boarded;
            return false;
        };
        const slot = cartridgeSlot(source_slot + 1);
        self.conveyor_target_dock = null;
        self.conveyor_target_slot = null;
        self.blocker_ship_id = null;
        self.blocker_target_dock = null;

        // A deep-storage ship cannot pass the ready-column hull on the same rail.
        // Move that hull onto a spare arm first, then use the cleared rail.
        const front_slot = (source_slot / 2) * 2 + 1;
        const blocker = if (slot.column == 0) self.slot_occupant[front_slot] else null;
        const target_dock = self.firstFreeDock(slot.deck, null) orelse {
            self.dispatch_block = .no_clear_dock;
            return false;
        };
        if (blocker) |blocker_id| {
            const blocker_dock = self.firstFreeDock(slot.deck, target_dock) orelse {
                self.dispatch_block = .need_two_clear_docks;
                return false;
            };
            self.slot_occupant[front_slot] = null;
            self.blocker_ship_id = blocker_id;
            self.blocker_target_dock = blocker_dock;
            self.blocker_origin_slot = @intCast(front_slot);
            self.conveyor_target_dock = if (!self.dockBusy(slot.dock_idx)) slot.dock_idx else target_dock;
            // If the original arm is occupied, reserve the first free arm for the
            // requested ship and the second for the temporary blocker.
            if (self.conveyor_target_dock.? == target_dock) {
                self.blocker_target_dock = self.firstFreeDock(slot.deck, target_dock).?;
            } else {
                self.blocker_target_dock = target_dock;
            }
            self.conveyor_stage = .move_blocker_outbound;
        } else {
            self.conveyor_target_dock = if (!self.dockBusy(slot.dock_idx)) slot.dock_idx else target_dock;
            self.conveyor_stage = .move_player_outbound;
        }

        self.conveyor_hull_x = slot.x;
        self.conveyor_hull_z = slot.lane_z;
        self.conveyor_keel_y = slot.keel_y;
        self.conveyor_mode = .outbound_to_dock;
        return true;
    }

    pub fn startConveyorInbound(self: *SpaceportState) bool {
        self.dispatch_block = .none;
        if (self.barricade_active) {
            self.dispatch_block = .barricade;
            return false;
        }
        if (self.held_dock == null or self.in_warehouse_bay or self.active_ship_id == null) {
            self.dispatch_block = .not_boarded;
            return false;
        }
        if (self.conveyor_mode != .idle or self.conveyor_stage != .idle or self.blocker_return_stage != .idle) {
            self.dispatch_block = .transfer_busy;
            return false;
        }

        const dock = dockSpec(self.held_dock.?);
        const slot_id = self.findReturnSlot(dock.deck) orelse {
            self.dispatch_block = .no_return_slot;
            return false;
        };
        const slot = cartridgeSlot(slot_id + 1);
        self.conveyor_target_slot = slot_id;
        self.conveyor_target_dock = null;
        self.conveyor_hull_x = DOCK_HOLD_X;
        self.conveyor_hull_z = dock.lane_z;
        self.conveyor_keel_y = dock.keel_y;
        self.conveyor_stage = .move_player_inbound;
        self.conveyor_mode = .inbound_to_bay;
        _ = slot;
        return true;
    }

    fn dockBusy(self: *const SpaceportState, idx: u8) bool {
        if (idx >= DOCK_COUNT) return true;
        if (self.temp_dock_ship[idx] != null) return true;
        if (self.held_dock != null and self.held_dock.? == idx and
            (!self.in_warehouse_bay or self.conveyor_mode != .idle))
        {
            return true;
        }
        return self.ai_cycle_active and idx == 2;
    }

    fn firstFreeDock(self: *const SpaceportState, deck: u8, exclude: ?u8) ?u8 {
        const first: u8 = deck * 4;
        const last = first + 4;
        var idx = first;
        while (idx < last) : (idx += 1) {
            if (exclude != null and exclude.? == idx) continue;
            if (!self.dockBusy(idx)) return idx;
        }
        return null;
    }

    fn slotPathClear(self: *const SpaceportState, slot_idx: u8) bool {
        const slot = cartridgeSlot(slot_idx + 1);
        if (self.slot_occupant[slot_idx] != null) return false;
        for (self.temp_dock_origin_slot) |reserved| {
            if (reserved != null and reserved.? == slot_idx) return false;
        }
        if (slot.column == 0) {
            const front_idx: usize = (slot_idx / 2) * 2 + 1;
            if (self.slot_occupant[front_idx] != null) return false;
        }
        return true;
    }

    fn findReturnSlot(self: *const SpaceportState, deck: u8) ?u8 {
        if (self.active_cartridge_slot) |home| {
            const home_slot = cartridgeSlot(home + 1);
            if (home_slot.deck == deck and self.slotPathClear(home)) return home;
            const front = (home / 2) * 2 + 1;
            if (cartridgeSlot(front + 1).deck == deck and self.slotPathClear(front)) return @intCast(front);
        }
        const first: u8 = deck * 8;
        const last = first + 8;
        var idx = first + 1;
        while (idx < last) : (idx += 2) {
            if (self.slotPathClear(idx)) return idx;
        }
        idx = first;
        while (idx < last) : (idx += 2) {
            if (self.slotPathClear(idx)) return idx;
        }
        return null;
    }

    pub fn triggerBarricadeDrill(self: *SpaceportState, on: bool) void {
        self.manual_drill = on;
        if (on) {
            self.barricade_active = true;
            self.clear_standoff_sec = 0.0;
        } else {
            self.barricade_active = false;
            self.clear_standoff_sec = 0.0;
        }
    }

    pub fn resetBarricade(self: *SpaceportState) void {
        self.manual_drill = false;
        self.barricade_active = false;
        self.clear_standoff_sec = 0.0;
    }

    pub fn triggerAiDreadnaughtCycle(self: *SpaceportState) bool {
        self.dispatch_block = .none;
        if (self.barricade_active) {
            self.dispatch_block = .barricade;
            return false;
        }
        if (self.dockBusy(2)) {
            self.dispatch_block = .no_clear_dock;
            return false;
        }
        if (self.ai_cycle_active or self.conveyor_mode != .idle or self.blocker_return_stage != .idle or
            self.active_ship_id != null or self.slot_occupant[5] != 5)
        {
            self.dispatch_block = .transfer_busy;
            return false;
        }
        self.ai_cycle_active = true;
        self.ai_phase_sec = 0.0;
        return true;
    }

    pub fn step(self: *SpaceportState, sample_opt: ?ApproachSample, dt: f32) StepOutcome {
        const cdt = m.clamp(dt, 0.001, 0.1);
        var out = StepOutcome{};

        if (self.release_grace_sec > 0.0) {
            self.release_grace_sec = @max(0.0, self.release_grace_sec - cdt);
        }
        if (self.wrong_bay_alert_sec > 0.0) {
            self.wrong_bay_alert_sec = @max(0.0, self.wrong_bay_alert_sec - cdt);
        }
        if (self.nose_in_alert_sec > 0.0) {
            self.nose_in_alert_sec = @max(0.0, self.nose_in_alert_sec - cdt);
        }
        self.return_guidance_active = false;
        self.backup_in_range = false;
        self.backup_aligned = false;
        if (sample_opt) |s| {
            if (s.craft == .dreadnaught and self.held_dock == null and !self.capture_active) {
                if (self.ensureAssignedReturnDock()) |assigned_idx| {
                    const assigned = dockSpec(assigned_idx);
                    const hold_pt = assigned.holdEye(.dreadnaught);
                    const d_dist = s.pos_qtp.sub(hold_pt).len();
                    self.return_guidance_active = true;
                    self.backup_dist_m = d_dist;
                    self.backup_aligned = s.fwd.x >= DREAD_BACKUP_MIN_FWD_X;
                    self.backup_in_range = d_dist <= DREAD_CATCH_RADIUS;
                } else {
                    self.backup_dist_m = 999.0;
                }
            }
        }

        // Step automated showcase Dreadnaught cycle (`0..34s`: conveyor out -> arm hold -> burn launch -> return catch -> roll in)
        const ai_was_active = self.ai_cycle_active;
        self.stepAiShowcase(cdt);
        if (ai_was_active and !self.ai_cycle_active) {
            self.next_departure_sec = DISPATCH_INTERVAL_SEC;
        } else if (!self.ai_cycle_active and self.next_departure_sec > 0.0) {
            self.next_departure_sec = @max(0.0, self.next_departure_sec - cdt);
        }
        if (!self.ai_cycle_active and self.next_departure_sec <= 0.0 and !self.barricade_active) {
            if (self.active_ship_id != null and self.active_cartridge_slot != null and
                self.active_cartridge_slot.? == SCHEDULED_SHIP_SLOT - 1 and self.in_warehouse_bay)
            {
                _ = self.startConveyorOutbound();
            } else if (self.active_ship_id == null and self.slot_occupant[SCHEDULED_SHIP_SLOT - 1] == SCHEDULED_SHIP_SLOT - 1) {
                _ = self.triggerAiDreadnaughtCycle();
            }
        }

        var target_reach: f32 = 0.0;
        var belt_lanes: [DOCK_COUNT]bool = @splat(false);
        var belt_directions: [DOCK_COUNT]f32 = @splat(1.0);
        self.transfer_carriage_active = false;
        if (self.ai_cycle_active or self.slot_occupant[5] == 5) {
            self.ship_x[5] = BAY_EAST_X + self.ai_x_offset;
            self.ship_y[5] = DECK_KEEL_Y[0];
            self.ship_z[5] = LANE_Z[2];
        }

        if (self.capture_active) {
            self.stepArmCapture(cdt, &out);
        } else if (sample_opt) |s| {
            // 1. Currently riding the 16-slot cartridge, held by a robot arm,
            //    or docked in a storage position.
            if (self.held_dock) |d_idx| {
                const d = dockSpec(d_idx);
                out.dock_idx = d_idx;
                if (self.active_ship_id != null and s.craft == .dreadnaught) {
                    if (self.conveyor_mode != .idle) {
                        self.stepCartridgeJob(cdt, &out, &belt_lanes, &belt_directions);
                    } else if (self.in_warehouse_bay) {
                        // Keep the command bridge at the actual cartridge column.
                        out.override_pos_qtp = self.playerDreadEye();
                        out.override_fwd = m.Vec3.init(1.0, 0.0, 0.0);
                        out.override_airspeed = 0.0;
                        out.override_throttle = 0.0;
                        if (!self.barricade_active and s.move_up > 0.25) {
                            _ = self.startConveyorOutbound();
                        }
                    } else {
                        self.updateArmHold(cdt, s, d, &out);
                    }
                } else if (self.conveyor_mode == .outbound_to_dock) {
                    // Legacy skiff tow path; Dreadnaughts use the 16-slot cartridge above.
                    const eye_off_x: f32 = 0.35;
                    const eye_y = d.keel_y + 2.5 + SKIFF_SEAT_EYE_LOCAL.y;
                    self.conveyor_hull_x = @min(DOCK_HOLD_X, self.conveyor_hull_x + 22.0 * cdt);
                    out.override_pos_qtp = m.Vec3.init(self.conveyor_hull_x + eye_off_x, eye_y, d.lane_z);
                    out.override_fwd = m.Vec3.init(1.0, 0.0, 0.0);
                    out.override_airspeed = 0.0;
                    out.override_throttle = 0.0;
                    markBeltLane(&belt_lanes, &belt_directions, d_idx, 1.0);
                    if (self.conveyor_hull_x >= DOCK_HOLD_X - 0.05) {
                        self.conveyor_hull_x = DOCK_HOLD_X;
                        self.conveyor_mode = .idle;
                        self.in_warehouse_bay = false;
                        self.intent_hold_sec = 0.0;
                        const start_eye = m.Vec3.init(DOCK_HOLD_X + eye_off_x, eye_y, d.lane_z);
                        self.beginArmCapture(d_idx, .skiff, true, start_eye, m.Vec3.init(1, 0, 0), 0.0, 0.0, 0.0, 0.0);
                        out.action = .capture_started;
                        out.dock_idx = d_idx;
                        out.override_pos_qtp = start_eye;
                    }
                } else if (self.conveyor_mode == .inbound_to_bay) {
                    const eye_off_x: f32 = 0.35;
                    const eye_y = d.keel_y + 2.5 + SKIFF_SEAT_EYE_LOCAL.y;
                    self.conveyor_hull_x = @max(BAY_EAST_X, self.conveyor_hull_x - 22.0 * cdt);
                    out.override_pos_qtp = m.Vec3.init(self.conveyor_hull_x + eye_off_x, eye_y, d.lane_z);
                    out.override_fwd = m.Vec3.init(1.0, 0.0, 0.0);
                    out.override_airspeed = 0.0;
                    out.override_throttle = 0.0;
                    markBeltLane(&belt_lanes, &belt_directions, d_idx, -1.0);
                    if (self.conveyor_hull_x <= BAY_EAST_X + 0.05) {
                        self.conveyor_hull_x = BAY_EAST_X;
                        self.conveyor_mode = .idle;
                        self.in_warehouse_bay = true;
                        out.action = .conveyor_parked_in_bay;
                    }
                } else if (self.in_warehouse_bay) {
                    out.override_pos_qtp = d.bayEye(s.craft);
                    out.override_fwd = m.Vec3.init(1.0, 0.0, 0.0);
                    out.override_airspeed = 0.0;
                    out.override_throttle = 0.0;
                } else {
                    self.updateArmHold(cdt, s, d, &out);
                }
            } else {
                // 2. Free-flying vessel in Quincy Hub or Tau-9 Space: evaluate Spaceport Perimeter Radar!
                const eval_res = self.evaluateFreeFlight(s, cdt, &target_reach);
                out = eval_res;
                if (out.action == .auto_caught) {
                    belt_lanes[out.dock_idx] = false;
                }
            }
        }

        if (!self.capture_active and self.conveyor_mode == .idle and !self.ai_cycle_active) {
            self.stepBlockerReturn(cdt, &belt_lanes, &belt_directions);
        }

        // A belt is static unless that exact slipway is carrying a ship.
        if (self.ai_cycle_active and ((self.ai_phase_sec < 8.0) or (self.ai_phase_sec >= 26.0 and self.ai_phase_sec < 34.0))) {
            markBeltLane(&belt_lanes, &belt_directions, 2, if (self.ai_phase_sec < 8.0) 1.0 else -1.0);
        }
        var any_belt_moving = false;
        for (0..DOCK_COUNT) |i| {
            if (belt_lanes[i] and !self.barricade_active) {
                self.belt_phase_by_lane[i] = @mod(self.belt_phase_by_lane[i] + belt_directions[i] * 0.85 * cdt, 1.0);
                any_belt_moving = true;
            }
        }
        if (any_belt_moving and !self.barricade_active) {
            self.belt_phase = @mod(self.belt_phase + 0.85 * cdt, 1.0);
        }

        // Smooth mechanical animations
        const k_fast = 1.0 - @exp(-9.0 * cdt);
        const k_med = 1.0 - @exp(-5.5 * cdt);
        const want_barricade: f32 = if (self.barricade_active) 1.0 else 0.0;
        for (0..DOCK_COUNT) |i| {
            var want_clamp: f32 = if (self.dockBusy(@intCast(i)) and
                !(self.held_dock != null and self.held_dock.? == i and self.conveyor_mode != .idle)) 1.0 else 0.0;
            var want_reach: f32 = if (self.barricade_active) 0.0 else if (out.dock_idx == i) target_reach else 0.0;
            if (self.capture_active and self.capture_dock_idx == i) {
                const progress = self.captureProgress();
                want_clamp = m.smoothstep(0.28, 0.72, progress);
                want_reach = 1.0 - m.smoothstep(0.38, 0.88, progress);
            }
            self.arm_clamp_by_dock[i] = m.lerp(self.arm_clamp_by_dock[i], want_clamp, k_med);
            self.arm_reach_by_dock[i] = m.lerp(
                self.arm_reach_by_dock[i],
                want_reach,
                k_med,
            );
        }
        self.arm_clamp_anim = 0.0;
        self.arm_reach_anim = 0.0;
        for (self.arm_clamp_by_dock, self.arm_reach_by_dock) |clamp_amt, reach_amt| {
            self.arm_clamp_anim = @max(self.arm_clamp_anim, clamp_amt);
            self.arm_reach_anim = @max(self.arm_reach_anim, reach_amt);
        }
        self.arm_defend_anim = m.lerp(self.arm_defend_anim, want_barricade, k_fast);
        self.barricade_anim = m.lerp(self.barricade_anim, want_barricade, k_fast);

        return out;
    }

    pub fn captureProgress(self: *const SpaceportState) f32 {
        if (self.capture_duration_sec <= 0.0) return 1.0;
        return m.clamp(self.capture_elapsed_sec / self.capture_duration_sec, 0.0, 1.0);
    }

    fn rotateToward(start_dir: m.Vec3, target_dir: m.Vec3, amount: f32) m.Vec3 {
        const start = start_dir.normalize();
        const target = target_dir.normalize();
        const dot = m.clamp(start.dot(target), -1.0, 1.0);
        var axis = start.cross(target);
        if (axis.lenSq() < 1e-6) {
            if (dot > 0.999) return start;
            axis = m.Vec3.up;
        } else {
            axis = axis.normalize();
        }
        const angle = std.math.acos(dot) * m.clamp(amount, 0.0, 1.0);
        const cosine = @cos(angle);
        const sine = @sin(angle);
        return start.scale(cosine)
            .add(axis.cross(start).scale(sine))
            .add(axis.scale(axis.dot(start) * (1.0 - cosine)))
            .normalize();
    }

    fn beginArmCapture(
        self: *SpaceportState,
        dock_idx: u8,
        craft: cam_mod.CraftClass,
        from_conveyor: bool,
        start_pos: m.Vec3,
        start_fwd: m.Vec3,
        start_speed: f32,
        start_throttle: f32,
        spin_mag: f32,
        offset_dist: f32,
    ) void {
        const is_dread = craft == .dreadnaught;
        const max_catch_spd: f32 = if (is_dread) 14.0 else 7.5;
        const catch_r: f32 = if (is_dread) 30.0 else 11.5;
        const direction = if (start_fwd.lenSq() > 0.001) start_fwd.normalize() else m.Vec3.init(1, 0, 0);
        const turn_fraction = std.math.acos(m.clamp(direction.dot(m.Vec3.init(1, 0, 0)), -1.0, 1.0)) / std.math.pi;
        const speed_fraction = m.clamp(@abs(start_speed) / max_catch_spd, 0.0, 1.0);
        const spin_fraction = m.clamp(spin_mag / (if (is_dread) @as(f32, 1.45) else @as(f32, 0.85)), 0.0, 1.0);
        const offset_fraction = m.clamp(offset_dist / catch_r, 0.0, 1.0);

        self.held_dock = dock_idx;
        self.in_warehouse_bay = false;
        self.assigned_return_dock = null;
        self.return_guidance_active = false;
        self.wrong_bay_alert_sec = 0.0;
        self.nose_in_alert_sec = 0.0;
        self.conveyor_mode = .idle;
        self.conveyor_stage = .idle;
        self.capture_active = true;
        self.capture_from_conveyor = from_conveyor;
        self.capture_dock_idx = dock_idx;
        self.capture_elapsed_sec = 0.0;
        self.capture_duration_sec = m.clamp(
            15.0 + 18.0 * speed_fraction + 22.0 * turn_fraction + 20.0 * spin_fraction + 15.0 * offset_fraction,
            15.0,
            90.0,
        );
        self.capture_start_pos = start_pos;
        self.capture_target_pos = dockSpec(dock_idx).holdEye(craft);
        self.capture_start_fwd = direction;
        self.capture_start_airspeed = start_speed;
        self.capture_start_throttle = start_throttle;
        self.intent_hold_sec = 0.0;
    }

    fn stepArmCapture(self: *SpaceportState, dt: f32, out: *StepOutcome) void {
        self.capture_elapsed_sec = @min(self.capture_duration_sec, self.capture_elapsed_sec + dt);
        const progress = self.captureProgress();
        const position_t = m.smoothstep(0.0, 1.0, progress);
        const brake_t = m.smoothstep(0.0, 0.64, progress);
        const turn_t = m.smoothstep(0.12, 0.88, progress);
        const target_fwd = m.Vec3.init(1.0, 0.0, 0.0);
        const aligned_fwd = rotateToward(self.capture_start_fwd, target_fwd, turn_t);

        out.dock_idx = self.capture_dock_idx;
        out.override_pos_qtp = self.capture_start_pos.scale(1.0 - position_t).add(self.capture_target_pos.scale(position_t));
        out.override_fwd = aligned_fwd;
        out.override_airspeed = self.capture_start_airspeed * (1.0 - brake_t);
        out.override_throttle = self.capture_start_throttle * (1.0 - brake_t);

        if (self.capture_elapsed_sec >= self.capture_duration_sec) {
            self.capture_active = false;
            self.conveyor_hull_x = DOCK_HOLD_X;
            self.conveyor_hull_z = self.capture_target_pos.z;
            self.conveyor_keel_y = dockSpec(self.capture_dock_idx).keel_y;
            out.override_pos_qtp = self.capture_target_pos;
            out.override_fwd = target_fwd;
            out.override_airspeed = 0.0;
            out.override_throttle = 0.0;
            out.action = .auto_caught;
        }
    }

    fn playerDreadEye(self: *const SpaceportState) m.Vec3 {
        return m.Vec3.init(
            self.conveyor_hull_x + DREAD_SEAT_EYE_LOCAL.x + 18.0,
            self.conveyor_keel_y + DREAD_SEAT_EYE_LOCAL.y,
            self.conveyor_hull_z,
        );
    }

    fn moveToward(current: f32, target: f32, max_step: f32) f32 {
        if (current < target) return @min(target, current + max_step);
        return @max(target, current - max_step);
    }

    fn laneForZ(z: f32) u8 {
        var best: u8 = 0;
        var best_dist = std.math.inf(f32);
        for (LANE_Z, 0..) |lane_z, i| {
            const dist = @abs(z - lane_z);
            if (dist < best_dist) {
                best_dist = dist;
                best = @intCast(i);
            }
        }
        return best;
    }

    fn markBeltLane(active: *[DOCK_COUNT]bool, directions: *[DOCK_COUNT]f32, idx: u8, direction: f32) void {
        if (idx >= DOCK_COUNT) return;
        active[idx] = true;
        directions[idx] = direction;
    }

    fn stepCartridgeJob(
        self: *SpaceportState,
        dt: f32,
        out: *StepOutcome,
        active_lanes: *[DOCK_COUNT]bool,
        belt_directions: *[DOCK_COUNT]f32,
    ) void {
        if (self.barricade_active) {
            out.override_pos_qtp = self.playerDreadEye();
            out.override_fwd = m.Vec3.init(1.0, 0.0, 0.0);
            out.override_airspeed = 0.0;
            out.override_throttle = 0.0;
            return;
        }

        switch (self.conveyor_stage) {
            .move_blocker_outbound => {
                const id = self.blocker_ship_id orelse return;
                const lane = laneForZ(self.ship_z[id]);
                const deck_offset: u8 = if (self.ship_y[id] >= 25.0) 4 else 0;
                markBeltLane(active_lanes, belt_directions, deck_offset + lane, -1.0);
                self.ship_x[id] = moveToward(self.ship_x[id], TRANSFER_X, 14.0 * dt);
                if (self.ship_x[id] >= TRANSFER_X - 0.01) self.conveyor_stage = .move_blocker_laterally;
            },
            .move_blocker_laterally => {
                const id = self.blocker_ship_id orelse return;
                const dock = self.blocker_target_dock orelse return;
                self.transfer_carriage_active = true;
                self.transfer_carriage_z = self.ship_z[id];
                self.transfer_carriage_y = if (self.ship_y[id] < 25.0) 1.4 else 47.4;
                self.ship_x[id] = TRANSFER_X;
                self.ship_z[id] = moveToward(self.ship_z[id], dockSpec(dock).lane_z, 12.0 * dt);
                if (@abs(self.ship_z[id] - dockSpec(dock).lane_z) < 0.01) self.conveyor_stage = .move_blocker_to_arm;
            },
            .move_blocker_to_arm => {
                const id = self.blocker_ship_id orelse return;
                const dock = self.blocker_target_dock orelse return;
                markBeltLane(active_lanes, belt_directions, dock, 1.0);
                self.ship_x[id] = moveToward(self.ship_x[id], DOCK_HOLD_X, 14.0 * dt);
                if (self.ship_x[id] >= DOCK_HOLD_X - 0.01) {
                    self.ship_x[id] = DOCK_HOLD_X;
                    self.temp_dock_ship[dock] = id;
                    self.temp_dock_origin_slot[dock] = self.blocker_origin_slot;
                    self.conveyor_stage = .move_player_outbound;
                }
            },
            .move_player_outbound => {
                const source_lane = laneForZ(self.conveyor_hull_z);
                const source_deck_offset: u8 = if (self.conveyor_keel_y >= 25.0) 4 else 0;
                markBeltLane(
                    active_lanes,
                    belt_directions,
                    source_deck_offset + source_lane,
                    if (self.conveyor_hull_x < TRANSFER_X) 1.0 else -1.0,
                );
                self.conveyor_hull_x = moveToward(self.conveyor_hull_x, TRANSFER_X, 22.0 * dt);
                const dock = self.conveyor_target_dock orelse return;
                if (self.conveyor_hull_x >= TRANSFER_X - 0.01) {
                    self.conveyor_hull_x = TRANSFER_X;
                    if (@abs(self.conveyor_hull_z - dockSpec(dock).lane_z) > 0.01) {
                        self.conveyor_stage = .move_player_laterally;
                    } else {
                        self.conveyor_stage = .move_player_to_arm;
                    }
                }
            },
            .move_player_laterally => {
                const dock = self.conveyor_target_dock orelse return;
                self.transfer_carriage_active = true;
                self.transfer_carriage_z = self.conveyor_hull_z;
                self.transfer_carriage_y = if (self.conveyor_keel_y < 25.0) 1.4 else 47.4;
                self.conveyor_hull_x = TRANSFER_X;
                self.conveyor_hull_z = moveToward(self.conveyor_hull_z, dockSpec(dock).lane_z, 28.0 * dt);
                if (@abs(self.conveyor_hull_z - dockSpec(dock).lane_z) < 0.01) self.conveyor_stage = .move_player_to_arm;
            },
            .move_player_to_arm => {
                const dock = self.conveyor_target_dock orelse return;
                markBeltLane(active_lanes, belt_directions, dock, 1.0);
                self.conveyor_hull_x = moveToward(self.conveyor_hull_x, DOCK_HOLD_X, 22.0 * dt);
                    if (self.conveyor_hull_x >= DOCK_HOLD_X - 0.01) {
                        self.conveyor_hull_x = DOCK_HOLD_X;
                        self.held_dock = dock;
                        self.active_dread_slot = dock;
                        self.in_warehouse_bay = false;
                        self.conveyor_mode = .idle;
                        self.conveyor_stage = .idle;
                        self.intent_hold_sec = 0.0;
                        const start_eye = self.playerDreadEye();
                        self.beginArmCapture(dock, .dreadnaught, true, start_eye, m.Vec3.init(1, 0, 0), 0.0, 0.0, 0.0, 0.0);
                        out.action = .capture_started;
                        out.dock_idx = dock;
                        out.override_pos_qtp = start_eye;
                        out.override_fwd = m.Vec3.init(1.0, 0.0, 0.0);
                        out.override_airspeed = 0.0;
                        out.override_throttle = 0.0;
                    }
            },
            .move_player_inbound => {
                if (self.held_dock == null) return;
                const target_idx = self.conveyor_target_slot orelse return;
                const source_lane = laneForZ(self.conveyor_hull_z);
                const source_deck_offset: u8 = if (self.conveyor_keel_y >= 25.0) 4 else 0;
                markBeltLane(active_lanes, belt_directions, source_deck_offset + source_lane, -1.0);
                self.conveyor_hull_x = moveToward(self.conveyor_hull_x, TRANSFER_X, 22.0 * dt);
                if (self.conveyor_hull_x <= TRANSFER_X + 0.01) {
                    self.conveyor_hull_x = TRANSFER_X;
                    const target = cartridgeSlot(target_idx + 1);
                    if (@abs(self.conveyor_hull_z - target.lane_z) > 0.01) {
                        self.conveyor_stage = .move_player_inbound_laterally;
                    } else {
                        self.conveyor_stage = .move_player_to_cartridge;
                    }
                }
            },
            .move_player_inbound_laterally => {
                const target_idx = self.conveyor_target_slot orelse return;
                const target = cartridgeSlot(target_idx + 1);
                self.transfer_carriage_active = true;
                self.transfer_carriage_z = self.conveyor_hull_z;
                self.transfer_carriage_y = if (self.conveyor_keel_y < 25.0) 1.4 else 47.4;
                self.conveyor_hull_x = TRANSFER_X;
                self.conveyor_hull_z = moveToward(self.conveyor_hull_z, target.lane_z, 28.0 * dt);
                if (@abs(self.conveyor_hull_z - target.lane_z) < 0.01) self.conveyor_stage = .move_player_to_cartridge;
            },
            .move_player_to_cartridge => {
                const target_idx = self.conveyor_target_slot orelse return;
                const target = cartridgeSlot(target_idx + 1);
                markBeltLane(
                    active_lanes,
                    belt_directions,
                    target.dock_idx,
                    if (self.conveyor_hull_x < target.x) 1.0 else -1.0,
                );
                self.conveyor_hull_x = moveToward(self.conveyor_hull_x, target.x, 22.0 * dt);
                if (@abs(self.conveyor_hull_x - target.x) < 0.01) {
                    self.conveyor_hull_x = target.x;
                    if (self.active_ship_id) |id| {
                        self.slot_occupant[target_idx] = id;
                        self.ship_x[id] = target.x;
                        self.ship_y[id] = target.keel_y;
                        self.ship_z[id] = target.lane_z;
                    }
                    self.active_cartridge_slot = target_idx;
                    self.held_dock = target.dock_idx;
                    self.active_dread_slot = target.dock_idx;
                    self.conveyor_keel_y = target.keel_y;
                    self.in_warehouse_bay = true;
                    self.conveyor_mode = .idle;
                    self.conveyor_stage = .idle;
                    out.action = .conveyor_parked_in_bay;
                    self.beginBlockerReturn();
                }
            },
            .idle => {},
        }

        out.override_pos_qtp = self.playerDreadEye();
        out.override_fwd = m.Vec3.init(1.0, 0.0, 0.0);
        out.override_airspeed = 0.0;
        out.override_throttle = 0.0;
    }

    fn updateArmHold(self: *SpaceportState, dt: f32, s: ApproachSample, d: DockSpec, out: *StepOutcome) void {
        const stick_mag = @max(@abs(s.move_fwd), @abs(s.move_right));
        if (stick_mag > 0.35) {
            self.intent_hold_sec += dt;
        } else {
            self.intent_hold_sec = @max(0.0, self.intent_hold_sec - dt * 2.0);
        }
        const thrust_intent = @abs(s.move_up) > 0.15 or @abs(s.throttle) > 0.08 or s.boost;
        const stick_intent = self.intent_hold_sec >= 0.18;
        if (!self.barricade_active and (thrust_intent or stick_intent)) {
            self.held_dock = null;
            self.intent_hold_sec = 0.0;
            self.release_grace_sec = 2.6;
            if (s.craft == .dreadnaught) {
                _ = self.ensureAssignedReturnDock();
            }
            if (self.active_cartridge_slot != null and self.active_cartridge_slot.? == SCHEDULED_SHIP_SLOT - 1) {
                self.next_departure_sec = DISPATCH_INTERVAL_SEC;
            }
            self.beginBlockerReturn();
            out.action = .auto_released;
            out.override_airspeed = if (s.move_up < -0.15 or s.throttle < -0.05) @as(f32, -4.5) else @max(s.airspeed, 8.5);
            out.override_throttle = if (s.move_up < -0.15) @as(f32, -0.22) else @max(s.throttle, 0.32);
        } else {
            out.override_pos_qtp = d.holdEye(s.craft);
            out.override_fwd = m.Vec3.init(1.0, 0.0, 0.0);
            out.override_airspeed = 0.0;
            out.override_throttle = 0.0;
        }
    }

    fn beginBlockerReturn(self: *SpaceportState) void {
        if (self.blocker_return_stage != .idle or self.conveyor_mode != .idle or self.ai_cycle_active or self.barricade_active) return;
        for (0..DOCK_COUNT) |i| {
            const dock: u8 = @intCast(i);
            const ship_id = self.temp_dock_ship[i] orelse continue;
            const origin = self.temp_dock_origin_slot[i] orelse continue;
            if (self.slot_occupant[origin] != null) continue;
            self.blocker_return_ship_id = ship_id;
            self.blocker_return_dock = dock;
            self.blocker_return_slot = origin;
            self.blocker_return_stage = .roll_off_arm;
            return;
        }
    }

    fn stepBlockerReturn(
        self: *SpaceportState,
        dt: f32,
        active_lanes: *[DOCK_COUNT]bool,
        belt_directions: *[DOCK_COUNT]f32,
    ) void {
        if (self.blocker_return_stage == .idle or self.barricade_active) return;
        const ship_id = self.blocker_return_ship_id orelse return;
        const dock_idx = self.blocker_return_dock orelse return;
        const slot_idx = self.blocker_return_slot orelse return;
        const slot = cartridgeSlot(slot_idx + 1);
        if (self.slot_occupant[slot_idx] != null) {
            self.blocker_return_stage = .idle;
            self.blocker_return_ship_id = null;
            self.blocker_return_dock = null;
            self.blocker_return_slot = null;
            return;
        }

        switch (self.blocker_return_stage) {
            .idle => return,
            .roll_off_arm => {
                markBeltLane(active_lanes, belt_directions, dock_idx, -1.0);
                self.ship_x[ship_id] = moveToward(self.ship_x[ship_id], TRANSFER_X, 14.0 * dt);
                if (self.ship_x[ship_id] <= TRANSFER_X + 0.01) {
                    self.ship_x[ship_id] = TRANSFER_X;
                    self.temp_dock_ship[dock_idx] = null;
                    self.blocker_return_stage = .lateral_to_cartridge;
                }
            },
            .lateral_to_cartridge => {
                self.transfer_carriage_active = true;
                self.transfer_carriage_z = self.ship_z[ship_id];
                self.transfer_carriage_y = if (slot.deck == 0) 1.4 else 47.4;
                self.ship_x[ship_id] = TRANSFER_X;
                self.ship_z[ship_id] = moveToward(self.ship_z[ship_id], slot.lane_z, 12.0 * dt);
                if (@abs(self.ship_z[ship_id] - slot.lane_z) < 0.01) {
                    self.ship_z[ship_id] = slot.lane_z;
                    self.blocker_return_stage = .roll_into_slot;
                }
            },
            .roll_into_slot => {
                markBeltLane(
                    active_lanes,
                    belt_directions,
                    slot.dock_idx,
                    if (slot.x > TRANSFER_X) 1.0 else -1.0,
                );
                self.ship_x[ship_id] = moveToward(self.ship_x[ship_id], slot.x, 14.0 * dt);
                if (@abs(self.ship_x[ship_id] - slot.x) < 0.01) {
                    self.ship_x[ship_id] = slot.x;
                    self.ship_y[ship_id] = slot.keel_y;
                    self.ship_z[ship_id] = slot.lane_z;
                    self.slot_occupant[slot_idx] = ship_id;
                    self.temp_dock_origin_slot[dock_idx] = null;
                    self.blocker_return_stage = .idle;
                    self.blocker_return_ship_id = null;
                    self.blocker_return_dock = null;
                    self.blocker_return_slot = null;
                    self.beginBlockerReturn();
                }
            },
        }
    }

    fn evaluateFreeFlight(self: *SpaceportState, s: ApproachSample, dt: f32, out_reach: *f32) StepOutcome {
        var out = StepOutcome{};
        const p = s.pos_qtp;

        // Spaceport occupies East Industrial Rim: x in [280..720], y in [-12..105], z in [-210..210].
        const near_z = @abs(p.z) <= 235.0;
        const near_y = p.y >= -28.0 and p.y <= 128.0;
        const in_east_sector = p.x >= 240.0 and p.x <= 920.0 and near_z and near_y;
        if (!in_east_sector) {
            if (self.barricade_active and !self.manual_drill) {
                self.clear_standoff_sec += dt;
                if (self.clear_standoff_sec >= 6.0) self.barricade_active = false;
            }
            return out;
        }

        // Find nearest of the 8 cantilevered edge docks
        var best_idx: u8 = 0;
        var best_dist: f32 = 1e18;
        var nearest_any_idx: u8 = 0;
        var nearest_any_dist: f32 = 1e18;
        var available_docks: usize = 0;
        for (0..8) |i| {
            const d = dockSpec(@intCast(i));
            const hp = d.holdEye(s.craft);
            const dist = p.sub(hp).len();
            if (dist < nearest_any_dist) {
                nearest_any_dist = dist;
                nearest_any_idx = @intCast(i);
            }
            if (self.dockBusy(@intCast(i))) continue;
            available_docks += 1;
            if (dist < best_dist) {
                best_dist = dist;
                best_idx = @intCast(i);
            }
        }
        if (available_docks == 0) best_idx = nearest_any_idx else self.all_arms_busy_warning = false;
        const nearest = dockSpec(best_idx);
        const hold_pt = nearest.holdEye(s.craft);
        const vel = s.fwd.scale(s.airspeed);

        // Velocity component closing toward the spaceport / dock face:
        // Approaching from open space (`p.x > PORTAL_WALL_X`): dangerous velocity is `-vel.x` (westward into docks/wall)
        // plus closing directly toward `hold_pt`.
        const to_dock = hold_pt.sub(p);
        const dist_dock = @max(to_dock.len(), 0.01);
        const closing_dock = vel.dot(to_dock.scale(1.0 / dist_dock));
        const dist_wall = @max(p.x - PORTAL_WALL_X, 0.5);
        const closing_wall = if (p.x > PORTAL_WALL_X) -vel.x else vel.x;
        const closing_spd = @max(closing_dock, closing_wall);

        const is_dread = (s.craft == .dreadnaught);
        const warn_dist: f32 = if (is_dread) 210.0 else 135.0;
        const close_dist: f32 = if (is_dread) 135.0 else 80.0;
        const catch_r: f32 = if (is_dread) 30.0 else 11.5;
        const max_catch_spd: f32 = if (is_dread) 14.0 else 7.5;
        const spin_mag = std.math.hypot(s.ang_vel_pitch, s.ang_vel_roll);

        // Crash defense only overrides the catch envelope when the approach is
        // genuinely unsafe. In particular, a calm Dreadnaught inside the arms'
        // rated capture speed must never be rejected by the TTI/spin heuristics.
        const tti = if (closing_spd > 0.5) (@min(dist_dock, dist_wall) / closing_spd) else 999.0;
        const fast_far = (dist_dock < warn_dist or dist_wall < warn_dist) and closing_spd > (if (is_dread) @as(f32, 32.0) else @as(f32, 21.5));
        const fast_near = (dist_dock < close_dist or dist_wall < close_dist) and closing_spd > (if (is_dread) @as(f32, 22.0) else @as(f32, 13.5));
        const tti_breach = tti < (if (is_dread) @as(f32, 1.7) else @as(f32, 3.2)) and
            closing_spd > (if (is_dread) @as(f32, 18.0) else @as(f32, 9.5));
        const wild_spin_approach = (dist_dock < close_dist) and
            closing_spd > (if (is_dread) @as(f32, 19.0) else @as(f32, 12.0)) and
            (spin_mag > 1.05 or @abs(s.fwd.y) > 0.68);
        // Aimed directly into warehouse masonry between dock mouths at speed:
        const off_lane = @abs(p.z - nearest.lane_z) > 22.0 or @abs(p.y - hold_pt.y) > 16.0;
        const wall_ram = p.x > PORTAL_WALL_X and p.x < PORTAL_WALL_X + 95.0 and off_lane and
            closing_wall > (if (is_dread) @as(f32, 14.0) else @as(f32, 8.5));

        if (fast_far or fast_near or tti_breach or wild_spin_approach or wall_ram) {
            self.barricade_active = true;
            self.clear_standoff_sec = 0.0;
        }

        // Active Barricade / Defend / Repulsor Rejection!
        if (self.barricade_active) {
            const safe_dist: f32 = if (is_dread) 165.0 else 105.0;
            const calm_speed = @abs(s.airspeed) <= @min(max_catch_spd, 6.0) and
                @abs(s.throttle) < 0.10 and !s.boost and spin_mag < 0.55;
            const near_dock_rearm = dist_dock < (if (is_dread) @as(f32, 100.0) else @as(f32, 58.0));
            const distant_rearm = dist_dock > safe_dist;
            if (!self.manual_drill and calm_speed and (near_dock_rearm or distant_rearm)) {
                self.clear_standoff_sec += dt;
                if (self.clear_standoff_sec >= 2.0) {
                    self.barricade_active = false;
                    self.clear_standoff_sec = 0.0;
                }
            } else {
                self.clear_standoff_sec = 0.0;
            }
        }

        if (self.barricade_active) {
            const reject_plane_x: f32 = if (is_dread) (DOCK_HOLD_X + 62.0) else (DOCK_HOLD_X + 34.0);
            if (p.x < reject_plane_x and p.x > PORTAL_WALL_X - 40.0 and @abs(p.z) < 205.0) {
                var pushed = p;
                pushed.x = reject_plane_x + 4.0;
                // Deflect ship outward (+X) away from the barricaded spaceport!
                var def_fwd = m.Vec3.init(@max(@abs(s.fwd.x), 0.75), s.fwd.y * 0.35, s.fwd.z * 0.45).normalize();
                if (def_fwd.x < 0.5) def_fwd = m.Vec3.init(1.0, 0.0, 0.0);
                out.action = .crash_rejected;
                out.dock_idx = best_idx;
                out.override_pos_qtp = pushed;
                out.override_fwd = def_fwd;
                out.override_airspeed = @max(@abs(s.airspeed) * 0.45, 11.0);
                out.override_throttle = 0.0;
                return out;
            }
            return out;
        }

        if (available_docks == 0) {
            if (!self.all_arms_busy_warning) {
                self.all_arms_busy_warning = true;
                out.action = .all_docks_busy;
                out.dock_idx = nearest_any_idx;
            }
            return out;
        }

        // Slow-Approach Robotic Arm Tracking & Auto-Catch!
        if (self.release_grace_sec <= 0.0) {
            if (is_dread) {
                const assigned_idx = self.ensureAssignedReturnDock() orelse {
                    if (!self.all_arms_busy_warning) {
                        self.all_arms_busy_warning = true;
                        out.action = .all_docks_busy;
                        out.dock_idx = nearest_any_idx;
                    }
                    return out;
                };

                // 1. Wrong-bay rejection: a Dreadnaught may ONLY dock at its assigned bay.
                for (0..DOCK_COUNT) |i| {
                    const other_idx: u8 = @intCast(i);
                    if (other_idx == assigned_idx) continue;
                    const other = dockSpec(other_idx);
                    const ohp = other.holdEye(.dreadnaught);
                    const odist = p.sub(ohp).len();
                    const in_other_mouth = p.x < (DOCK_HOLD_X + 34.0) and p.x > (PORTAL_WALL_X - 25.0) and
                        @abs(p.z - other.lane_z) < 28.0 and @abs(p.y - ohp.y) < 19.0;
                    if (odist <= 34.0 or in_other_mouth) {
                        self.wrong_bay_alert_sec = 4.5;
                        self.last_rejected_bay = other_idx;
                        var pushed = p;
                        pushed.x = @max(p.x, DOCK_HOLD_X + 56.0);
                        out.action = .wrong_bay_rejected;
                        out.dock_idx = other_idx;
                        out.override_pos_qtp = pushed;
                        out.override_airspeed = 0.0;
                        out.override_throttle = 0.0;
                        return out;
                    }
                }

                // 2. Assigned bay orientation & stern-first backing check (no 180° flip in arms/conveyor!).
                const assigned = dockSpec(assigned_idx);
                const a_hold = assigned.holdEye(.dreadnaught);
                const a_dist = p.sub(a_hold).len();
                const aligned_stern_in = s.fwd.x >= DREAD_BACKUP_MIN_FWD_X;
                const in_assigned_mouth = p.x < (DOCK_HOLD_X + 30.0) and p.x > (PORTAL_WALL_X - 25.0) and
                    @abs(p.z - assigned.lane_z) < 28.0 and @abs(p.y - a_hold.y) < 19.0;

                if (!aligned_stern_in and (a_dist <= DREAD_CATCH_RADIUS + 6.0 or in_assigned_mouth)) {
                    self.nose_in_alert_sec = 4.5;
                    self.last_rejected_bay = assigned_idx;
                    var pushed = p;
                    pushed.x = @max(p.x, DOCK_HOLD_X + 58.0);
                    out.action = .nose_in_rejected;
                    out.dock_idx = assigned_idx;
                    out.override_pos_qtp = pushed;
                    out.override_airspeed = 0.0;
                    out.override_throttle = 0.0;
                    return out;
                }

                out.dock_idx = assigned_idx;
                const track_r: f32 = 85.0;
                if (aligned_stern_in and a_dist < track_r) {
                    out_reach.* = m.clamp(1.0 - (a_dist / track_r), 0.0, 1.0);
                }

                // Allow smooth stern-first backing with Q (`throttle` in [-0.35..0.12], `move_up <= 0.12`).
                const calm_backup = aligned_stern_in and
                    @abs(s.airspeed) <= max_catch_spd and
                    @abs(s.ang_vel_pitch) < 1.25 and
                    @abs(s.ang_vel_roll) < 1.45 and
                    s.throttle >= -0.35 and s.throttle <= 0.12 and
                    !s.boost and
                    s.move_up <= 0.12;

                if (a_dist <= DREAD_CATCH_RADIUS and calm_backup) {
                    self.beginArmCapture(assigned_idx, .dreadnaught, false, p, s.fwd, s.airspeed, s.throttle, spin_mag, a_dist);
                    out.action = .capture_started;
                    out.dock_idx = assigned_idx;
                    out.override_pos_qtp = p;
                    out.override_fwd = s.fwd;
                    out.override_airspeed = s.airspeed;
                    out.override_throttle = s.throttle;
                }
            } else {
                const track_r: f32 = 38.0;
                if (dist_dock < track_r) {
                    out_reach.* = m.clamp(1.0 - (dist_dock / track_r), 0.0, 1.0);
                }
                const calm = @abs(s.airspeed) <= max_catch_spd and
                    @abs(s.ang_vel_pitch) < 0.65 and
                    @abs(s.ang_vel_roll) < 0.85 and
                    @abs(s.throttle) <= 0.16 and
                    !s.boost and
                    @abs(s.move_up) < 0.12;

                if (dist_dock <= catch_r and calm) {
                    self.beginArmCapture(best_idx, s.craft, false, p, s.fwd, s.airspeed, s.throttle, spin_mag, dist_dock);
                    out.action = .capture_started;
                    out.dock_idx = best_idx;
                    out.override_pos_qtp = p;
                    out.override_fwd = s.fwd;
                    out.override_airspeed = s.airspeed;
                    out.override_throttle = s.throttle;
                }
            }
        }
        return out;
    }

    fn stepAiShowcase(self: *SpaceportState, dt: f32) void {
        if (self.barricade_active) {
            self.ai_thrust = 0.0;
            self.ai_arm_clamp = 0.0;
            self.ai_x_offset = @max(0.0, self.ai_x_offset - 28.0 * dt);
            if (self.ai_x_offset <= 0.01) self.ai_cycle_active = false;
            return;
        }
        if (!self.ai_cycle_active) {
            self.ai_x_offset = 0.0;
            self.ai_arm_clamp = 0.0;
            self.ai_thrust = 0.0;
            return;
        }
        self.ai_phase_sec += dt;
        const t = self.ai_phase_sec;
        if (t < 8.0) {
            // 0..8s: Conveyor belt carries AI Dreadnaught 153m from Ready Bay (515) to Edge Dock (668)
            const u = m.smoothstep(0.0, 8.0, t);
            self.ai_x_offset = 153.0 * u;
            self.ai_arm_clamp = m.smoothstep(6.2, 8.0, t);
            self.ai_thrust = 0.0;
        } else if (t < 11.5) {
            // 8..11.5s: Robotic arms hold Dreadnaught over open space; fusion drives spool up at t=10s!
            self.ai_x_offset = 153.0;
            self.ai_thrust = m.smoothstep(9.8, 11.4, t);
            self.ai_arm_clamp = 1.0 - m.smoothstep(10.8, 11.5, t);
        } else if (t < 19.0) {
            // 11.5..19s: Auto-released! Dreadnaught accelerates out into Tau-9 space (+X)
            const u = (t - 11.5) / 7.5;
            self.ai_x_offset = 153.0 + 240.0 * u * u;
            self.ai_arm_clamp = 0.0;
            self.ai_thrust = 1.0 - m.smoothstep(16.5, 18.8, t);
        } else if (t < 26.0) {
            // 19..26s: Slow approach back into robotic catch arms!
            const u = 1.0 - m.smoothstep(19.0, 25.5, t);
            self.ai_x_offset = 153.0 + 240.0 * u;
            self.ai_arm_clamp = m.smoothstep(24.5, 26.0, t);
            self.ai_thrust = 0.18 * (1.0 - m.smoothstep(24.5, 25.8, t));
        } else if (t < 34.0) {
            // 26..34s: Conveyor retracts Dreadnaught back into warehouse staging bay
            const u = 1.0 - m.smoothstep(26.5, 34.0, t);
            self.ai_x_offset = 153.0 * u;
            self.ai_arm_clamp = 1.0 - m.smoothstep(26.0, 27.0, t);
            self.ai_thrust = 0.0;
        } else {
            self.ai_cycle_active = false;
            self.ai_phase_sec = 0.0;
            self.ai_x_offset = 0.0;
            self.ai_arm_clamp = 0.0;
            self.ai_thrust = 0.0;
        }
    }

    pub fn publishRuntime(self: *const SpaceportState, state: *state_mod.StateStore) void {
        const l1_away: f32 = if (self.active_dread_slot != null and self.active_dread_slot.? == 1) 1.0 else 0.0;
        const u2_away: f32 = if (self.active_dread_slot != null and self.active_dread_slot.? == 6) 1.0 else 0.0;
        state.setRuntime(DREAD_L1_AWAY_VAR, l1_away, true) catch {};
        state.setRuntime(DREAD_U2_AWAY_VAR, u2_away, true) catch {};
        state.setRuntime("sp_conv_phase", self.belt_phase, true) catch {};
        state.setRuntime("sp_conv_active", if (self.conveyor_mode != .idle or self.ai_cycle_active) 1.0 else 0.0, true) catch {};
        const player_sled_active = self.conveyor_mode != .idle or
            (self.capture_active and self.capture_from_conveyor and self.captureProgress() < 0.82);
        state.setRuntime("sp_player_on_conv", if (player_sled_active) 1.0 else 0.0, true) catch {};
        state.setRuntime("sp_arm_held", if (self.held_dock != null and !self.in_warehouse_bay and self.conveyor_mode == .idle) 1.0 else 0.0, true) catch {};
        state.setRuntime("sp_arm_clamp", self.arm_clamp_anim, true) catch {};
        state.setRuntime("sp_arm_reach", self.arm_reach_anim, true) catch {};
        state.setRuntime("sp_arm_defend", self.arm_defend_anim, true) catch {};
        state.setRuntime("sp_barricade", self.barricade_anim, true) catch {};
        state.setRuntime("sp_alert", if (self.barricade_active) 1.0 else 0.0, true) catch {};
        state.setRuntime("sp_ai_x", self.ai_x_offset, true) catch {};
        state.setRuntime("sp_ai_clamp", self.ai_arm_clamp, true) catch {};
        state.setRuntime("sp_ai_thrust", self.ai_thrust, true) catch {};
        const ai_sled_active = !self.ai_cycle_active or self.ai_phase_sec < 8.0 or self.ai_phase_sec >= 26.0;
        state.setRuntime("sp_ai_sled", if (ai_sled_active) 1.0 else 0.0, true) catch {};
        state.setRuntime("sp_next_ship_slot", @floatFromInt(SCHEDULED_SHIP_SLOT), true) catch {};
        state.setRuntime("sp_next_departure_sec", self.next_departure_sec, true) catch {};
        const scheduled_player_rolling = self.active_ship_id != null and
            self.active_cartridge_slot != null and self.active_cartridge_slot.? == SCHEDULED_SHIP_SLOT - 1 and
            (self.conveyor_mode != .idle or (self.held_dock != null and !self.in_warehouse_bay));
        state.setRuntime("sp_dispatch_rolling", if (self.ai_cycle_active or scheduled_player_rolling) 1.0 else 0.0, true) catch {};
        state.setRuntime("sp_xfer_active", if (self.transfer_carriage_active) 1.0 else 0.0, true) catch {};
        state.setRuntime("sp_xfer_z", self.transfer_carriage_z, true) catch {};
        state.setRuntime("sp_xfer_y", self.transfer_carriage_y, true) catch {};

        const ret_active = self.return_guidance_active and self.assigned_return_dock != null;
        state.setRuntime("sp_return_active", if (ret_active) 1.0 else 0.0, true) catch {};
        state.setRuntime("sp_assign_bay_num", if (ret_active) @floatFromInt(self.assigned_return_dock.? + 1) else 0.0, true) catch {};
        state.setRuntime("sp_wrong_bay_alert", if (self.wrong_bay_alert_sec > 0.0) 1.0 else 0.0, true) catch {};
        state.setRuntime("sp_nose_in_alert", if (self.nose_in_alert_sec > 0.0) 1.0 else 0.0, true) catch {};
        state.setRuntime("sp_backup_dist", self.backup_dist_m, true) catch {};
        state.setRuntime("sp_backup_aligned", if (self.backup_aligned) 1.0 else 0.0, true) catch {};
        state.setRuntime("sp_backup_in_range", if (self.backup_in_range) 1.0 else 0.0, true) catch {};

        for (0..CARTRIDGE_CAPACITY) |i| {
            var name: [32]u8 = undefined;
            const x_name = std.fmt.bufPrint(&name, "sp_ship_{d}_x", .{i}) catch continue;
            state.setRuntime(x_name, self.ship_x[i], true) catch {};
            const y_name = std.fmt.bufPrint(&name, "sp_ship_{d}_y", .{i}) catch continue;
            state.setRuntime(y_name, self.ship_y[i], true) catch {};
            const z_name = std.fmt.bufPrint(&name, "sp_ship_{d}_z", .{i}) catch continue;
            state.setRuntime(z_name, self.ship_z[i], true) catch {};

            const slot_name = std.fmt.bufPrint(&name, "sp_slot_{d}_present", .{i + 1}) catch continue;
            const present = self.slot_occupant[i] != null and !(i == 5 and self.ai_cycle_active);
            state.setRuntime(slot_name, if (present) 1.0 else 0.0, true) catch {};
        }

        for (0..DOCK_COUNT) |i| {
            var name: [32]u8 = undefined;
            const phase_name = std.fmt.bufPrint(&name, "sp_conv_phase_{d}", .{i}) catch continue;
            state.setRuntime(phase_name, self.belt_phase_by_lane[i], true) catch {};
            const clamp_name = std.fmt.bufPrint(&name, "sp_arm_clamp_{d}", .{i}) catch continue;
            state.setRuntime(clamp_name, self.arm_clamp_by_dock[i], true) catch {};
            const reach_name = std.fmt.bufPrint(&name, "sp_arm_reach_{d}", .{i}) catch continue;
            state.setRuntime(reach_name, self.arm_reach_by_dock[i], true) catch {};
            const busy_name = std.fmt.bufPrint(&name, "sp_dock_busy_{d}", .{i}) catch continue;
            const player_docked = self.held_dock != null and self.held_dock.? == i and
                !self.in_warehouse_bay and self.conveyor_mode == .idle;
            const occupied = self.temp_dock_ship[i] != null or player_docked or (self.ai_cycle_active and i == 2);
            state.setRuntime(busy_name, if (occupied) 1.0 else 0.0, true) catch {};
            const assign_name = std.fmt.bufPrint(&name, "sp_assign_dock_{d}", .{i}) catch continue;
            const is_assigned = ret_active and self.assigned_return_dock.? == i;
            state.setRuntime(assign_name, if (is_assigned) 1.0 else 0.0, true) catch {};
        }
    }
};

// ============================================================================
// 2. CITYWIDE UNDERGROUND MAGLEV SUBWAY (Line A: y = -8.0m, Line B: y = -14.0m)
// ============================================================================

pub const SUBWAY_FLOOR_Y: f32 = -8.0;
pub const NS_SUBWAY_FLOOR_Y: f32 = -14.0;
pub const CAR_HALF_LEN: f32 = 7.15;
pub const CAR_HALF_WID: f32 = 1.25;
/// Exterior hull extents including aerodynamic nose cones (`±9.40m` long, `±1.48m` wide).
pub const CAR_OUTER_HALF_LEN: f32 = 9.40;
pub const CAR_OUTER_HALF_WID: f32 = 1.48;
/// Lateral hit envelope from track centerline (`1.48m` car half-width + `0.18m` body clearance = `1.66m`).
/// Stays strictly clear of the station platform edge (`1.80m` from track centerline).
pub const CAR_HIT_HALF_WID: f32 = 1.66;
/// Minimum train speed (m/s) that is immediately lethal on impact with a pedestrian on the tracks.
pub const TRAIN_LETHAL_SPEED: f32 = 0.50;
/// Exact clear doorway half-width between open sliding door leaves (`±1.38m` visual aperture).
pub const DOOR_HALF_WID: f32 = 1.28;
pub const DOOR_OPEN_MIN: f32 = 0.72;
pub const STOPPED_VEL_MAX: f32 = 0.15;

pub const RidingCar = enum(u8) {
    none = 0,
    ew = 1,
    ns = 2,
};

pub const TrainHit = struct {
    line: RidingCar = .none,
    speed: f32 = 0.0,
};
/// East-West Express track centerline Z, and stops along X:
///   0: West Guilds (-168), 1: Central Apron (+16), 2: East Refinery (+168), 3: Dreadnaught Spaceport (+320)
pub const EW_TRACK_Z: f32 = -25.2;
pub const EW_STOPS_X = [4]f32{ -168.0, 16.0, 168.0, 320.0 };
/// Train yaw per station, chosen so its local +Z door wall faces the platform.
/// EW platforms are on +Z; keeping the table per stop allows future stations to differ.
pub const EW_DOOR_YAW_BY_STOP = [4]f32{ 0.0, 0.0, 0.0, 0.0 };

/// North-South Loop track centerline X, and stops along Z:
///   0: North Citadel (-168), 1: Central Apron (-22), 2: South Grand Souk (+168)
pub const NS_TRACK_X: f32 = -18.8;
pub const NS_STOPS_Z = [3]f32{ -168.0, -22.0, 168.0 };
/// NS platforms are on +X. Yaw +90 turns the local +Z door wall toward them.
pub const NS_DOOR_YAW_BY_STOP = [3]f32{ 90.0, 90.0, 90.0 };

pub const MaglevLine = struct {
    pos: f32,
    vel: f32 = 0.0,
    cur_stop: u8,
    target_stop: u8,
    dir: i8 = 1,
    dwell_sec: f32 = 4.5,
    doors_anim: f32 = 1.0,

    pub fn requestStop(self: *MaglevLine, stop_idx: u8, max_stop: u8) void {
        const idx = @min(stop_idx, max_stop);
        self.target_stop = idx;
        if (self.dwell_sec > 0.6 and idx != self.cur_stop) {
            // Close doors promptly and depart toward requested stop!
            self.dwell_sec = 0.45;
        }
    }

    /// Simulate this line forward to a requested station and return ETA in
    /// in-game minutes (the world clock runs 3 in-game minutes per real second).
    pub fn etaGameMinutes(self: *const MaglevLine, stops: []const f32, max_speed: f32, stop_idx: u8) f32 {
        if (stops.len == 0) return 3000.0;
        const target_stop: usize = @min(@as(usize, stop_idx), stops.len - 1);
        const target = stops[target_stop];
        if (@as(usize, self.cur_stop) == target_stop and @abs(self.vel) < 0.5 and self.doors_anim >= 0.72) return 0.0;

        var sim = self.*;
        var elapsed_sec: f32 = 0.0;
        const step_sec: f32 = 0.10;
        while (elapsed_sec < 60.0) : (elapsed_sec += step_sec) {
            _ = sim.stepLine(stops, max_speed, step_sec);
            if (@as(usize, sim.cur_stop) == target_stop and @abs(sim.pos - target) < 0.08 and @abs(sim.vel) < 0.5 and sim.doors_anim >= 0.72) {
                return elapsed_sec * 3.0;
            }
        }
        return 180.0;
    }

    fn stepLine(self: *MaglevLine, stops: []const f32, max_speed: f32, dt: f32) f32 {
        const prev_pos = self.pos;
        const cdt = m.clamp(dt, 0.001, 0.1);
        const goal_x = stops[self.target_stop];
        const dist = goal_x - self.pos;

        if (@abs(dist) < 0.08 and @abs(self.vel) < 0.5) {
            self.pos = goal_x;
            self.vel = 0.0;
            self.cur_stop = self.target_stop;
            self.doors_anim = m.lerp(self.doors_anim, 1.0, 1.0 - @exp(-10.0 * cdt));
            if (self.dwell_sec > 0.0) {
                self.dwell_sec -= cdt;
            } else {
                // Advance automatic shuttle schedule along the line
                const last: i32 = @intCast(stops.len - 1);
                var next_i: i32 = @as(i32, self.cur_stop) + self.dir;
                if (next_i > last) {
                    self.dir = -1;
                    next_i = @max(last - 1, 0);
                } else if (next_i < 0) {
                    self.dir = 1;
                    next_i = @min(1, last);
                }
                self.target_stop = @intCast(next_i);
                self.dwell_sec = 5.5;
            }
            return self.pos - prev_pos;
        }

        // Doors must seal before maglev accelerates
        self.doors_anim = m.lerp(self.doors_anim, 0.0, 1.0 - @exp(-12.0 * cdt));
        if (self.doors_anim > 0.12) {
            return 0.0;
        }

        const dir_sign: f32 = if (dist >= 0.0) 1.0 else -1.0;
        const abs_d = @abs(dist);
        // Smooth braking envelope `v <= sqrt(2 * a_brake * d)` with `a_brake = 24 m/s^2`
        const brake_cap = @sqrt(2.0 * 24.0 * abs_d);
        const want_spd = @min(max_speed, brake_cap);
        const target_vel = dir_sign * want_spd;
        const accel: f32 = 28.0;
        const dv = m.clamp(target_vel - self.vel, -accel * cdt, accel * cdt);
        self.vel += dv;
        self.pos += self.vel * cdt;
        if ((dist > 0 and self.pos >= goal_x) or (dist < 0 and self.pos <= goal_x)) {
            self.pos = goal_x;
            self.vel = 0.0;
            self.cur_stop = self.target_stop;
            self.dwell_sec = 5.5;
        }
        return self.pos - prev_pos;
    }
};

pub const SubwayStepResult = struct {
    /// World `(dx, dz)` to carry the player along when standing inside a moving maglev car!
    carry_dx: f32 = 0.0,
    carry_dz: f32 = 0.0,
    /// Non-`.none` when a moving maglev train struck a non-riding player on the tracks this tick.
    hit_by_train: RidingCar = .none,
    hit_speed: f32 = 0.0,
    /// Dynamic walkable rects (moving car interiors + open station door thresholds).
    rects: [6]cam_mod.WalkBounds = undefined,
    rect_count: usize = 0,
};

pub const SubwayState = struct {
    /// Starts docked right at Central Apron Station (`stop 1`, `x = +16.0`, `y = -8.0m`) heading East toward Spaceport!
    ew: MaglevLine = .{
        .pos = EW_STOPS_X[1],
        .cur_stop = 1,
        .target_stop = 1,
        .dir = 1,
        .dwell_sec = 7.0,
        .doors_anim = 1.0,
    },
    /// Starts docked at Central Apron Transfer (`stop 1`, `z = -22.0`, `y = -14.0m`).
    ns: MaglevLine = .{
        .pos = NS_STOPS_Z[1],
        .cur_stop = 1,
        .target_stop = 1,
        .dir = 1,
        .dwell_sec = 8.0,
        .doors_anim = 1.0,
    },
    /// Previous tick positions for swept moving-train collision checks.
    prev_ew_x: f32 = EW_STOPS_X[1],
    prev_ns_z: f32 = NS_STOPS_Z[1],
    /// Explicit passenger latch: once inside a train car, the ONLY way out is through open doors at a stopped station.
    riding_car: RidingCar = .none,

    pub fn resetRiding(self: *SubwayState) void {
        self.riding_car = .none;
    }

    pub fn isEwDoorsOpen(self: *const SubwayState) bool {
        return self.ew.doors_anim >= DOOR_OPEN_MIN and @abs(self.ew.vel) < STOPPED_VEL_MAX;
    }

    pub fn isNsDoorsOpen(self: *const SubwayState) bool {
        return self.ns.doors_anim >= DOOR_OPEN_MIN and @abs(self.ns.vel) < STOPPED_VEL_MAX;
    }

    pub fn isRiding(self: *const SubwayState) bool {
        return self.riding_car != .none;
    }

    /// Swept lethal collision test against both moving maglev trains.
    /// Safe anywhere on station platforms (outside `CAR_HIT_HALF_WID`) and while riding inside the car.
    pub fn checkMovingTrainHit(self: *const SubwayState, player_pos: m.Vec3, player_floor_y: f32, dt: f32) TrainHit {
        const inv_dt: f32 = 1.0 / @max(dt, 0.001);

        // Line A (East-West Express at y = -8.0m, z = -25.2)
        if (self.riding_car != .ew and @abs(player_floor_y - SUBWAY_FLOOR_Y) < 1.35) {
            const dx = @abs(self.ew.pos - self.prev_ew_x);
            const spd = @max(@abs(self.ew.vel), dx * inv_dt);
            if (spd >= TRAIN_LETHAL_SPEED) {
                const min_x = @min(self.prev_ew_x, self.ew.pos) - CAR_OUTER_HALF_LEN - 0.24;
                const max_x = @max(self.prev_ew_x, self.ew.pos) + CAR_OUTER_HALF_LEN + 0.24;
                if (player_pos.x >= min_x and player_pos.x <= max_x and
                    @abs(player_pos.z - EW_TRACK_Z) <= CAR_HIT_HALF_WID)
                {
                    return .{ .line = .ew, .speed = spd };
                }
            }
        }

        // Line B (North-South Loop at y = -14.0m, x = -18.8)
        if (self.riding_car != .ns and @abs(player_floor_y - NS_SUBWAY_FLOOR_Y) < 1.35) {
            const dz = @abs(self.ns.pos - self.prev_ns_z);
            const spd = @max(@abs(self.ns.vel), dz * inv_dt);
            if (spd >= TRAIN_LETHAL_SPEED) {
                const min_z = @min(self.prev_ns_z, self.ns.pos) - CAR_OUTER_HALF_LEN - 0.24;
                const max_z = @max(self.prev_ns_z, self.ns.pos) + CAR_OUTER_HALF_LEN + 0.24;
                if (player_pos.z >= min_z and player_pos.z <= max_z and
                    @abs(player_pos.x - NS_TRACK_X) <= CAR_HIT_HALF_WID)
                {
                    return .{ .line = .ns, .speed = spd };
                }
            }
        }

        return .{};
    }

    pub fn step(self: *SubwayState, player_pos: m.Vec3, player_floor_y: f32, dt: f32) SubwayStepResult {
        var res = SubwayStepResult{};

        const prev_ew_x = self.ew.pos;
        const prev_ns_z = self.ns.pos;
        const prev_ew_vel = self.ew.vel;
        const prev_ns_vel = self.ns.vel;
        self.prev_ew_x = prev_ew_x;
        self.prev_ns_z = prev_ns_z;

        // Latch passenger ONLY if already standing inside a STOPPED car interior BEFORE it accelerates.
        // A player standing on the open tracks when a moving train arrives is NEVER latched — they are killed!
        if (self.riding_car == .none) {
            const on_ew_level = @abs(player_floor_y - SUBWAY_FLOOR_Y) < 1.35;
            const on_ns_level = @abs(player_floor_y - NS_SUBWAY_FLOOR_Y) < 1.35;
            if (on_ew_level and @abs(prev_ew_vel) < STOPPED_VEL_MAX and
                player_pos.x >= prev_ew_x - CAR_HALF_LEN and player_pos.x <= prev_ew_x + CAR_HALF_LEN and
                player_pos.z >= EW_TRACK_Z - CAR_HALF_WID and player_pos.z <= EW_TRACK_Z + CAR_HALF_WID)
            {
                self.riding_car = .ew;
            } else if (on_ns_level and @abs(prev_ns_vel) < STOPPED_VEL_MAX and
                player_pos.z >= prev_ns_z - CAR_HALF_LEN and player_pos.z <= prev_ns_z + CAR_HALF_LEN and
                player_pos.x >= NS_TRACK_X - CAR_HALF_WID and player_pos.x <= NS_TRACK_X + CAR_HALF_WID)
            {
                self.riding_car = .ns;
            }
        }

        const dx_ew = self.ew.stepLine(&EW_STOPS_X, 52.0, dt);
        const dz_ns = self.ns.stepLine(&NS_STOPS_Z, 44.0, dt);

        // Swept collision check: if a moving train hits a non-riding pedestrian on the tracks, kill immediately!
        const hit = self.checkMovingTrainHit(player_pos, player_floor_y, dt);
        res.hit_by_train = hit.line;
        res.hit_speed = hit.speed;

        // Unconditionally carry latched passenger with their train car (even if stunned or against a wall)
        switch (self.riding_car) {
            .ew => res.carry_dx = dx_ew,
            .ns => res.carry_dz = dz_ns,
            .none => {},
        }

        // 1. Moving EW Maglev Car Interior walkable rect (Line A, y = -8.0m)
        res.rects[res.rect_count] = .{
            .min_x = self.ew.pos - CAR_HALF_LEN,
            .max_x = self.ew.pos + CAR_HALF_LEN,
            .min_z = EW_TRACK_Z - CAR_HALF_WID,
            .max_z = EW_TRACK_Z + CAR_HALF_WID,
            .y0 = SUBWAY_FLOOR_Y,
            .y1 = SUBWAY_FLOOR_Y,
            .ramp_axis = 0,
        };
        res.rect_count += 1;

        // Open doorway threshold bridge between EW car and active station platform (`z = -23.4 .. -17.4`)
        // Strictly matches the open sliding door aperture (±DOOR_HALF_WID) and requires train to be stopped.
        if (self.isEwDoorsOpen()) {
            const sx = self.ew.pos;
            res.rects[res.rect_count] = .{
                .min_x = sx - DOOR_HALF_WID,
                .max_x = sx + DOOR_HALF_WID,
                .min_z = EW_TRACK_Z + 0.5,
                .max_z = -22.8,
                .y0 = SUBWAY_FLOOR_Y,
                .y1 = SUBWAY_FLOOR_Y,
                .ramp_axis = 0,
            };
            res.rect_count += 1;
        }

        // 2. Moving NS Maglev Car Interior walkable rect (Line B, y = -14.0m)
        res.rects[res.rect_count] = .{
            .min_x = NS_TRACK_X - CAR_HALF_WID,
            .max_x = NS_TRACK_X + CAR_HALF_WID,
            .min_z = self.ns.pos - CAR_HALF_LEN,
            .max_z = self.ns.pos + CAR_HALF_LEN,
            .y0 = NS_SUBWAY_FLOOR_Y,
            .y1 = NS_SUBWAY_FLOOR_Y,
            .ramp_axis = 0,
        };
        res.rect_count += 1;

        // Open doorway threshold bridge between NS car and active station platform (`x = -17.0 .. -11.2`)
        if (self.isNsDoorsOpen()) {
            const sz = self.ns.pos;
            res.rects[res.rect_count] = .{
                .min_x = NS_TRACK_X + 0.5,
                .max_x = -16.4,
                .min_z = sz - DOOR_HALF_WID,
                .max_z = sz + DOOR_HALF_WID,
                .y0 = NS_SUBWAY_FLOOR_Y,
                .y1 = NS_SUBWAY_FLOOR_Y,
                .ramp_axis = 0,
            };
            res.rect_count += 1;
        }

        return res;
    }

    fn pushOutsideBox(px: *f32, pz: *f32, min_x: f32, max_x: f32, min_z: f32, max_z: f32) void {
        if (px.* <= min_x or px.* >= max_x or pz.* <= min_z or pz.* >= max_z) return;
        const d_left = px.* - min_x;
        const d_right = max_x - px.*;
        const d_north = pz.* - min_z;
        const d_south = max_z - pz.*;
        const best = @min(@min(d_left, d_right), @min(d_north, d_south));
        if (best == d_south) {
            pz.* = max_z;
        } else if (best == d_north) {
            pz.* = min_z;
        } else if (best == d_right) {
            px.* = max_x;
        } else {
            px.* = min_x;
        }
    }

    /// Absolute post-step invariant:
    /// 1) Once inside a train car, the player can NEVER fall through the floor, clip through the
    ///    walls/windows/ends, or escape while stunned or moving. The ONLY exit is walking out
    ///    through the open sliding doors while the train is stopped at a station.
    /// 2) When outside a STOPPED train car, the player can ONLY board through open sliding doors —
    ///    walking into the solid exterior hull, closed doors, or nose cones pushes them cleanly out.
    pub fn enforceContainment(self: *SubwayState, ctrl: *cam_mod.SeatedController) void {
        var fx = ctrl.seat_anchor.x + ctrl.scoot_offset.x;
        var fz = ctrl.seat_anchor.z + ctrl.scoot_offset.z;

        if (self.riding_car == .none) {
            const on_ew_level = @abs(ctrl.floor_y - SUBWAY_FLOOR_Y) < 1.35;
            const on_ns_level = @abs(ctrl.floor_y - NS_SUBWAY_FLOOR_Y) < 1.35;

            if (on_ew_level and @abs(self.ew.vel) < TRAIN_LETHAL_SPEED) {
                const doors_open = self.isEwDoorsOpen();
                const in_door_x = fx >= self.ew.pos - DOOR_HALF_WID and fx <= self.ew.pos + DOOR_HALF_WID;
                if (doors_open and in_door_x and fz <= EW_TRACK_Z + CAR_HALF_WID + 0.08 and fz >= EW_TRACK_Z - CAR_HALF_WID - 0.08) {
                    self.riding_car = .ew;
                } else if (doors_open and in_door_x and fz > EW_TRACK_Z + CAR_HALF_WID and fz <= -23.30) {
                    // Walking smoothly through the open doorway threshold into the car
                    return;
                } else {
                    // Solid exterior hull collision against stopped EW train (nose cones, sides, closed doors)
                    const pad: f32 = 0.20;
                    pushOutsideBox(
                        &fx,
                        &fz,
                        self.ew.pos - CAR_OUTER_HALF_LEN - pad,
                        self.ew.pos + CAR_OUTER_HALF_LEN + pad,
                        EW_TRACK_Z - CAR_OUTER_HALF_WID - pad,
                        EW_TRACK_Z + CAR_OUTER_HALF_WID + pad,
                    );
                    ctrl.scoot_offset.x = fx - ctrl.seat_anchor.x;
                    ctrl.scoot_offset.z = fz - ctrl.seat_anchor.z;
                    return;
                }
            } else if (on_ns_level and @abs(self.ns.vel) < TRAIN_LETHAL_SPEED) {
                const doors_open = self.isNsDoorsOpen();
                const in_door_z = fz >= self.ns.pos - DOOR_HALF_WID and fz <= self.ns.pos + DOOR_HALF_WID;
                if (doors_open and in_door_z and fx <= NS_TRACK_X + CAR_HALF_WID + 0.08 and fx >= NS_TRACK_X - CAR_HALF_WID - 0.08) {
                    self.riding_car = .ns;
                } else if (doors_open and in_door_z and fx > NS_TRACK_X + CAR_HALF_WID and fx <= -16.90) {
                    // Walking smoothly through the open doorway threshold into the car
                    return;
                } else {
                    // Solid exterior hull collision against stopped NS train
                    const pad: f32 = 0.20;
                    pushOutsideBox(
                        &fx,
                        &fz,
                        NS_TRACK_X - CAR_OUTER_HALF_WID - pad,
                        NS_TRACK_X + CAR_OUTER_HALF_WID + pad,
                        self.ns.pos - CAR_OUTER_HALF_LEN - pad,
                        self.ns.pos + CAR_OUTER_HALF_LEN + pad,
                    );
                    ctrl.scoot_offset.x = fx - ctrl.seat_anchor.x;
                    ctrl.scoot_offset.z = fz - ctrl.seat_anchor.z;
                    return;
                }
            }
        }

        const target_floor_y: f32 = switch (self.riding_car) {
            .none => return,
            .ew => blk: {
                const doors_open = self.isEwDoorsOpen();
                const in_door_x = fx >= self.ew.pos - DOOR_HALF_WID and fx <= self.ew.pos + DOOR_HALF_WID;
                if (doors_open and in_door_x and fz >= -23.35) {
                    // Legitimately exited through the open sliding doors onto the station platform.
                    self.riding_car = .none;
                    return;
                }

                const min_x = self.ew.pos - CAR_HALF_LEN;
                const max_x = self.ew.pos + CAR_HALF_LEN;
                const min_z = EW_TRACK_Z - CAR_HALF_WID;
                const max_z_wall = EW_TRACK_Z + CAR_HALF_WID;

                if (doors_open and in_door_x and fz > max_z_wall) {
                    // Crossing the open doorway aperture: stay strictly between the door jambs.
                    fx = m.clamp(fx, self.ew.pos - DOOR_HALF_WID, self.ew.pos + DOOR_HALF_WID);
                    fz = m.clamp(fz, min_z, -23.30);
                } else {
                    fx = m.clamp(fx, min_x, max_x);
                    fz = m.clamp(fz, min_z, max_z_wall);
                }
                break :blk SUBWAY_FLOOR_Y;
            },
            .ns => blk: {
                const doors_open = self.isNsDoorsOpen();
                const in_door_z = fz >= self.ns.pos - DOOR_HALF_WID and fz <= self.ns.pos + DOOR_HALF_WID;
                if (doors_open and in_door_z and fx >= -16.95) {
                    // Legitimately exited through the open sliding doors onto the station platform.
                    self.riding_car = .none;
                    return;
                }

                const min_z = self.ns.pos - CAR_HALF_LEN;
                const max_z = self.ns.pos + CAR_HALF_LEN;
                const min_x = NS_TRACK_X - CAR_HALF_WID;
                const max_x_wall = NS_TRACK_X + CAR_HALF_WID;

                if (doors_open and in_door_z and fx > max_x_wall) {
                    // Crossing the open doorway aperture: stay strictly between the door jambs.
                    fz = m.clamp(fz, self.ns.pos - DOOR_HALF_WID, self.ns.pos + DOOR_HALF_WID);
                    fx = m.clamp(fx, min_x, -16.90);
                } else {
                    fx = m.clamp(fx, min_x, max_x_wall);
                    fz = m.clamp(fz, min_z, max_z);
                }
                break :blk NS_SUBWAY_FLOOR_Y;
            },
        };

        // Apply hard XZ + floor + ceiling lock inside the car
        ctrl.scoot_offset.x = fx - ctrl.seat_anchor.x;
        ctrl.scoot_offset.z = fz - ctrl.seat_anchor.z;
        ctrl.is_falling = false;
        ctrl.fall_elapsed_sec = 0.0;
        if (@abs(ctrl.floor_y - target_floor_y) > 1e-5) {
            ctrl.setFloorElevation(target_floor_y);
        }
        ctrl.scoot_offset.y = m.clamp(ctrl.scoot_offset.y, 0.0, 0.85);
        if (ctrl.scoot_offset.y <= 0.0 and ctrl.vel_y < 0.0) {
            ctrl.vel_y = 0.0;
        }
    }

    pub fn publishRuntime(self: *const SubwayState, state: *state_mod.StateStore) void {
        state.setRuntime("sub_ew_x", self.ew.pos, true) catch {};
        state.setRuntime("sub_ew_door_yaw", EW_DOOR_YAW_BY_STOP[self.ew.cur_stop], true) catch {};
        state.setRuntime("sub_ew_doors", self.ew.doors_anim, true) catch {};
        state.setRuntime("sub_ew_moving", if (@abs(self.ew.vel) > 0.5) 1.0 else 0.0, true) catch {};
        state.setRuntime("sub_ew_stop", @floatFromInt(self.ew.cur_stop), true) catch {};
        state.setRuntime("sub_ns_z", self.ns.pos, true) catch {};
        state.setRuntime("sub_ns_door_yaw", NS_DOOR_YAW_BY_STOP[self.ns.cur_stop], true) catch {};
        state.setRuntime("sub_ns_doors", self.ns.doors_anim, true) catch {};
        state.setRuntime("sub_ns_moving", if (@abs(self.ns.vel) > 0.5) 1.0 else 0.0, true) catch {};
        state.setRuntime("sub_ns_stop", @floatFromInt(self.ns.cur_stop), true) catch {};
    }

    pub fn nearestArrivals(self: *const SubwayState, x: f32, z: f32) SubwayArrivals {
        var ew_idx: usize = 0;
        var ew_dist_sq: f32 = std.math.inf(f32);
        for (EW_STOPS_X, 0..) |sx, i| {
            const dx = sx - x;
            const dz = EW_TRACK_Z - z;
            const d2 = dx * dx + dz * dz;
            if (d2 < ew_dist_sq) {
                ew_dist_sq = d2;
                ew_idx = i;
            }
        }
        var ns_idx: usize = 0;
        var ns_dist_sq: f32 = std.math.inf(f32);
        for (NS_STOPS_Z, 0..) |sz, i| {
            const dx = NS_TRACK_X - x;
            const dz = sz - z;
            const d2 = dx * dx + dz * dz;
            if (d2 < ns_dist_sq) {
                ns_dist_sq = d2;
                ns_idx = i;
            }
        }
        return .{
            .ew_stop = @intCast(ew_idx),
            .ns_stop = @intCast(ns_idx),
            .ew_distance_m = @sqrt(ew_dist_sq),
            .ns_distance_m = @sqrt(ns_dist_sq),
            .ew_eta_min = self.ew.etaGameMinutes(&EW_STOPS_X, 52.0, @intCast(ew_idx)),
            .ns_eta_min = self.ns.etaGameMinutes(&NS_STOPS_Z, 44.0, @intCast(ns_idx)),
        };
    }
};

pub const SubwayArrivals = struct {
    ew_stop: u8,
    ns_stop: u8,
    ew_distance_m: f32,
    ns_distance_m: f32,
    ew_eta_min: f32,
    ns_eta_min: f32,
};

// ============================================================================
// 3. UNIT TESTS
// ============================================================================

test "conveyor carries dreadnaught to edge dock and robotic arms auto-release on intentional movement" {
    var sp = SpaceportState{};
    const bay_eye = sp.boardStagedDreadnaught(1);
    try std.testing.expect(sp.in_warehouse_bay);
    try std.testing.expectApproxEqAbs(@as(f32, BAY_EAST_X + 18.0), bay_eye.x, 1e-3);

    // Engage conveyor outbound (`move_up > 0.25`)
    var sample = ApproachSample{
        .pos_qtp = bay_eye,
        .fwd = m.Vec3.init(1, 0, 0),
        .airspeed = 0,
        .throttle = 0,
        .ang_vel_pitch = 0,
        .ang_vel_roll = 0,
        .move_fwd = 0,
        .move_right = 0,
        .move_up = 1.0,
        .boost = false,
        .craft = .dreadnaught,
    };
    _ = sp.step(sample, 0.05);
    try std.testing.expectEqual(ConveyorMode.outbound_to_dock, sp.conveyor_mode);

    sample.move_up = 0.0;
    var started_capture = false;
    for (0..200) |_| {
        const res = sp.step(sample, 0.05);
        if (res.override_pos_qtp) |p| sample.pos_qtp = p;
        if (res.action == .capture_started) {
            started_capture = true;
            break;
        }
    }
    try std.testing.expect(started_capture);
    try std.testing.expect(sp.capture_active);
    try std.testing.expect(!sp.in_warehouse_bay);
    try std.testing.expectEqual(@as(?u8, 1), sp.held_dock);
    var captured = false;
    for (0..1800) |_| {
        const res = sp.step(sample, 0.05);
        if (res.override_pos_qtp) |p| sample.pos_qtp = p;
        if (res.action == .auto_caught) {
            captured = true;
            break;
        }
    }
    try std.testing.expect(captured);
    try std.testing.expect(!sp.capture_active);

    // Zero/noise input keeps Dreadnaught safely clamped by robotic arms
    sample.move_fwd = 0.1;
    const held_res = sp.step(sample, 0.05);
    try std.testing.expectEqual(ApproachAction.none, held_res.action);
    try std.testing.expect(sp.held_dock != null);

    // Intentional thrust (`E` / `move_up = 1.0`) triggers immediate auto-release!
    sample.move_up = 1.0;
    const rel_res = sp.step(sample, 0.05);
    try std.testing.expectEqual(ApproachAction.auto_released, rel_res.action);
    try std.testing.expect(sp.held_dock == null);
    try std.testing.expect(sp.release_grace_sec > 2.0);
}

test "all sixteen cartridge berths map to two deep positions on eight lanes" {
    try std.testing.expectEqual(@as(f32, 365.0), cartridgeSlot(1).x);
    try std.testing.expectEqual(@as(f32, 515.0), cartridgeSlot(2).x);
    try std.testing.expectEqual(@as(u8, 2), cartridgeSlot(6).dock_idx);
    try std.testing.expectEqual(@as(u8, 0), cartridgeSlot(6).deck);
    try std.testing.expectEqual(@as(u8, 1), cartridgeSlot(6).column);
    try std.testing.expectEqual(@as(u8, 6), cartridgeSlot(14).dock_idx);
    try std.testing.expectEqual(@as(u8, 1), cartridgeSlot(14).deck);

    for (1..CARTRIDGE_CAPACITY + 1) |slot_id_usize| {
        var sp = SpaceportState{};
        const slot_id: u8 = @intCast(slot_id_usize);
        const slot = cartridgeSlot(slot_id);
        const eye = sp.boardCartridgeShip(slot_id) orelse return error.TestUnexpectedResult;
        try std.testing.expectApproxEqAbs(slot.x + 18.0, eye.x, 1e-4);
        try std.testing.expect(sp.slot_occupant[slot_id - 1] == null);
        try std.testing.expect(sp.disembarkDreadnaught() != null);
        try std.testing.expectEqual(@as(?u8, slot_id - 1), sp.slot_occupant[slot_id - 1]);
    }
}

test "deep cartridge berth stages the blocking hull on a spare arm then returns it" {
    var idle = SpaceportState{};
    _ = idle.step(null, 0.1);
    for (idle.belt_phase_by_lane) |phase| try std.testing.expectEqual(@as(f32, 0.0), phase);

    var sp = SpaceportState{};
    const bay_eye = sp.boardCartridgeShip(5) orelse return error.TestUnexpectedResult;
    try std.testing.expect(sp.startConveyorOutbound());
    try std.testing.expectEqual(ConveyorStage.move_blocker_outbound, sp.conveyor_stage);

    var sample = ApproachSample{
        .pos_qtp = bay_eye,
        .fwd = m.Vec3.init(1, 0, 0),
        .airspeed = 0,
        .throttle = 0,
        .ang_vel_pitch = 0,
        .ang_vel_roll = 0,
        .move_fwd = 0,
        .move_right = 0,
        .move_up = 0,
        .boost = false,
        .craft = .dreadnaught,
    };
    var reached = false;
    for (0..600) |_| {
        const res = sp.step(sample, 0.1);
        if (res.override_pos_qtp) |pos| sample.pos_qtp = pos;
        if (res.action == .capture_started) {
            reached = true;
            break;
        }
    }
    try std.testing.expect(reached);
    var caught = false;
    for (0..1800) |_| {
        const res = sp.step(sample, 0.05);
        if (res.override_pos_qtp) |pos| sample.pos_qtp = pos;
        if (res.action == .auto_caught) {
            caught = true;
            break;
        }
    }
    try std.testing.expect(caught);
    try std.testing.expectEqual(@as(?u8, 5), sp.temp_dock_ship[0]);
    try std.testing.expectEqual(@as(?u8, 2), sp.held_dock);

    sample.move_up = 1.0;
    const release = sp.step(sample, 0.05);
    try std.testing.expectEqual(ApproachAction.auto_released, release.action);
    try std.testing.expect(sp.blocker_return_stage != .idle);

    sample = .{
        .pos_qtp = m.Vec3.init(1000, 100, 1000),
        .fwd = m.Vec3.init(1, 0, 0),
        .airspeed = 0,
        .throttle = 0,
        .ang_vel_pitch = 0,
        .ang_vel_roll = 0,
        .move_fwd = 0,
        .move_right = 0,
        .move_up = 0,
        .boost = false,
        .craft = .dreadnaught,
    };
    for (0..400) |_| {
        _ = sp.step(sample, 0.1);
        if (sp.blocker_return_stage == .idle) break;
    }
    try std.testing.expectEqual(BlockerReturnStage.idle, sp.blocker_return_stage);
    try std.testing.expectEqual(@as(?u8, 5), sp.slot_occupant[5]);
    try std.testing.expect(sp.temp_dock_ship[0] == null);
}

test "scheduled departure counts down and starts only the named berth 06 cycle" {
    var sp = SpaceportState{};
    sp.next_departure_sec = 0.15;
    _ = sp.step(null, 0.1);
    try std.testing.expect(!sp.ai_cycle_active);
    _ = sp.step(null, 0.1);
    try std.testing.expect(sp.ai_cycle_active);
    _ = sp.step(null, 0.1);
    try std.testing.expect(sp.ai_x_offset > 0.0);
}

test "subway publishes nearest-station arrivals in in-game minutes" {
    var subway = SubwayState{};
    const apron = subway.nearestArrivals(0.0, 14.0);
    try std.testing.expectEqual(@as(u8, 1), apron.ew_stop);
    try std.testing.expectEqual(@as(u8, 1), apron.ns_stop);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), apron.ew_eta_min, 1e-4);

    subway.ew.doors_anim = 0.0;
    subway.ew.dwell_sec = 0.0;
    const next = subway.nearestArrivals(320.0, -20.0);
    try std.testing.expectEqual(@as(u8, 3), next.ew_stop);
    try std.testing.expect(next.ew_eta_min >= 0.0 and next.ew_eta_min < 180.0);
    try std.testing.expect(next.ns_eta_min >= 0.0 and next.ns_eta_min < 180.0);
}

test "subway door-side maps face each station platform" {
    for (EW_DOOR_YAW_BY_STOP) |yaw| {
        try std.testing.expectApproxEqAbs(@as(f32, 0.0), yaw, 1e-4);
    }
    for (NS_DOOR_YAW_BY_STOP) |yaw| {
        try std.testing.expectApproxEqAbs(@as(f32, 90.0), yaw, 1e-4);
    }

    var subway = SubwayState{};
    var state = state_mod.StateStore.init(std.testing.allocator);
    defer state.deinit();
    subway.publishRuntime(&state);
    try std.testing.expectApproxEqAbs(
        NS_DOOR_YAW_BY_STOP[subway.ns.cur_stop],
        state.getOrDefault("sub_ns_door_yaw", -1.0),
        1e-4,
    );
    subway.ns.cur_stop = 2;
    subway.publishRuntime(&state);
    try std.testing.expectApproxEqAbs(
        NS_DOOR_YAW_BY_STOP[2],
        state.getOrDefault("sub_ns_door_yaw", -1.0),
        1e-4,
    );
}

test "robotic arms auto-catch slow approach and barricade/reject suspected crash" {
    var sp = SpaceportState{};
    const d0 = dockSpec(0);
    const hold_pt = d0.holdEye(.skiff);

    // 1. Slow, calm approach -> auto-catch!
    const slow_sample = ApproachSample{
        .pos_qtp = hold_pt.add(m.Vec3.init(5.0, 0.0, 0.0)),
        .fwd = m.Vec3.init(-1, 0, 0),
        .airspeed = 4.2,
        .throttle = 0.0,
        .ang_vel_pitch = 0.0,
        .ang_vel_roll = 0.0,
        .move_fwd = 0,
        .move_right = 0,
        .move_up = 0,
        .boost = false,
        .craft = .skiff,
    };
    const start_res = sp.step(slow_sample, 0.05);
    try std.testing.expectEqual(ApproachAction.capture_started, start_res.action);
    try std.testing.expect(sp.capture_duration_sec >= 15.0 and sp.capture_duration_sec <= 90.0);
    var caught = false;
    for (0..1800) |_| {
        const catch_res = sp.step(slow_sample, 0.05);
        if (catch_res.action == .auto_caught) {
            caught = true;
            try std.testing.expectApproxEqAbs(hold_pt.x, catch_res.override_pos_qtp.?.x, 0.01);
            break;
        }
    }
    try std.testing.expect(caught);
    try std.testing.expectEqual(@as(?u8, 0), sp.held_dock);

    // Release and clear grace period
    sp.held_dock = null;
    sp.release_grace_sec = 0.0;

    // 2. High-speed reckless incoming vector -> Barricade + Reject/Deflect!
    const crash_sample = ApproachSample{
        .pos_qtp = hold_pt.add(m.Vec3.init(18.0, 0.0, 0.0)),
        .fwd = m.Vec3.init(-1, 0, 0),
        .airspeed = 26.0,
        .throttle = 0.9,
        .ang_vel_pitch = 0.2,
        .ang_vel_roll = 0.4,
        .move_fwd = 0,
        .move_right = 0,
        .move_up = 1.0,
        .boost = true,
        .craft = .skiff,
    };
    const rej_res = sp.step(crash_sample, 0.05);
    try std.testing.expect(sp.barricade_active);
    try std.testing.expectEqual(ApproachAction.crash_rejected, rej_res.action);
    try std.testing.expect(rej_res.override_pos_qtp.?.x > DOCK_HOLD_X + 30.0);
    try std.testing.expect(rej_res.override_fwd.?.x > 0.5);
}

test "Dreadnaught must back into assigned bay stern-first; wrong bay and nose-in are rejected" {
    var sp = SpaceportState{};
    sp.assigned_return_dock = 1; // Bay 02 (Lower L1 / Lane B)

    // 1. Entering a non-assigned bay (Bay 01 / dock 0) is rejected by the hangar!
    const wrong_target = dockSpec(0).holdEye(.dreadnaught);
    const wrong_sample = ApproachSample{
        .pos_qtp = wrong_target.add(m.Vec3.init(18.0, 0.0, 0.0)),
        .fwd = m.Vec3.init(1.0, 0.0, 0.0),
        .airspeed = -6.0,
        .throttle = -0.15,
        .ang_vel_pitch = 0.0,
        .ang_vel_roll = 0.0,
        .move_fwd = 0.0,
        .move_right = 0.0,
        .move_up = -1.0,
        .boost = false,
        .craft = .dreadnaught,
    };
    const wrong_res = sp.step(wrong_sample, 0.05);
    try std.testing.expectEqual(ApproachAction.wrong_bay_rejected, wrong_res.action);
    try std.testing.expectEqual(@as(u8, 0), wrong_res.dock_idx);
    try std.testing.expect(sp.held_dock == null);
    try std.testing.expect(sp.wrong_bay_alert_sec > 0.0);
    try std.testing.expect(wrong_res.override_pos_qtp.?.x >= DOCK_HOLD_X + 55.0);

    // 2. Entering the ASSIGNED bay nose-first (fwd = -X) is rejected (cannot 180 in bay)!
    const assigned_target = dockSpec(1).holdEye(.dreadnaught);
    const nose_in_sample = ApproachSample{
        .pos_qtp = assigned_target.add(m.Vec3.init(20.0, 0.0, 0.0)),
        .fwd = m.Vec3.init(-1.0, 0.0, 0.0),
        .airspeed = 6.0,
        .throttle = 0.0,
        .ang_vel_pitch = 0.0,
        .ang_vel_roll = 0.0,
        .move_fwd = 0.0,
        .move_right = 0.0,
        .move_up = 0.0,
        .boost = false,
        .craft = .dreadnaught,
    };
    const nose_res = sp.step(nose_in_sample, 0.05);
    try std.testing.expectEqual(ApproachAction.nose_in_rejected, nose_res.action);
    try std.testing.expect(sp.held_dock == null);
    try std.testing.expect(sp.nose_in_alert_sec > 0.0);
    try std.testing.expect(nose_res.override_pos_qtp.?.x >= DOCK_HOLD_X + 55.0);

    // 3. Backing into the ASSIGNED bay stern-first with Q (`fwd` near +X, negative airspeed & throttle) succeeds!
    const backup_sample = ApproachSample{
        .pos_qtp = assigned_target.add(m.Vec3.init(28.0, 0.0, 0.0)),
        .fwd = m.Vec3.init(0.86, 0.0, 0.51).normalize(), // ~30 deg off-axis, still stern-first
        .airspeed = -12.0,
        .throttle = -0.26,
        .ang_vel_pitch = 0.8,
        .ang_vel_roll = 0.8,
        .move_fwd = 0.0,
        .move_right = 0.0,
        .move_up = -1.0, // holding Q!
        .boost = false,
        .craft = .dreadnaught,
    };
    const start = sp.step(backup_sample, 0.05);
    try std.testing.expectEqual(ApproachAction.capture_started, start.action);
    try std.testing.expectEqual(@as(u8, 1), start.dock_idx);
    try std.testing.expect(sp.capture_duration_sec >= 15.0 and sp.capture_duration_sec <= 90.0);
    var caught = false;
    for (0..1000) |_| {
        const out = sp.step(backup_sample, 0.1);
        if (out.action == .auto_caught) {
            caught = true;
            try std.testing.expectEqual(@as(f32, 0.0), out.override_airspeed.?);
            try std.testing.expectApproxEqAbs(@as(f32, 1.0), out.override_fwd.?.x, 1e-3);
            break;
        }
    }
    try std.testing.expect(caught);
    try std.testing.expectEqual(@as(?u8, 1), sp.held_dock);
}

test "underground maglev subway carries passenger smoothly from Central Apron to Spaceport" {
    var sub = SubwayState{};
    // Passenger steps into EW car at Central Apron (`x = 16.0, z = -25.2, y = -8.0`) and presses Spaceport (`stop 3`)
    var px: f32 = EW_STOPS_X[1];
    const pz: f32 = EW_TRACK_Z;
    sub.ew.requestStop(3, 3);

    var ticks: usize = 0;
    while (ticks < 400) : (ticks += 1) {
        const sr = sub.step(m.Vec3.init(px, SUBWAY_FLOOR_Y + 1.58, pz), SUBWAY_FLOOR_Y, 0.05);
        px += sr.carry_dx;
        if (sub.ew.cur_stop == 3 and sub.ew.doors_anim > 0.85) break;
    }
    try std.testing.expectEqual(@as(u8, 3), sub.ew.cur_stop);
    try std.testing.expectApproxEqAbs(EW_STOPS_X[3], px, 0.5);
}

test "train car containment is absolute: only open doors at a stopped station allow exit" {
    var sub = SubwayState{};
    sub.ew.pos = EW_STOPS_X[1]; // 16.0
    sub.ew.cur_stop = 1;
    sub.ew.target_stop = 3;
    sub.ew.doors_anim = 0.0; // doors sealed, ready to move

    var ctrl = cam_mod.SeatedController{
        .seat_anchor = m.Vec3.init(EW_STOPS_X[1], SUBWAY_FLOOR_Y + 1.58, EW_TRACK_Z),
        .floor_y = SUBWAY_FLOOR_Y,
        .yaw = std.math.pi, // facing +Z (door wall)
        .walk_speed = 3.6,
        .has_bounds = true,
        .bounds_min_x = -26.5,
        .bounds_max_x = 26.5,
        .bounds_min_z = -26.5,
        .bounds_max_z = 26.5,
    };

    // 1. While moving at full speed AND stunned AND trying to walk/jump/pan through every wall,
    //    player stays strictly inside the EW car and NEVER falls through the floor.
    ctrl.fall_stun_sec = 2.0;
    for (0..80) |i| {
        const fx_before = ctrl.seat_anchor.x + ctrl.scoot_offset.x;
        const fz_before = ctrl.seat_anchor.z + ctrl.scoot_offset.z;
        const step_res = sub.step(m.Vec3.init(fx_before, ctrl.seat_anchor.y, fz_before), ctrl.floor_y, 0.05);
        ctrl.scoot_offset.x += step_res.carry_dx;
        ctrl.scoot_offset.z += step_res.carry_dz;
        ctrl.extra_count = step_res.rect_count;
        @memcpy(ctrl.extra_bounds[0..step_res.rect_count], step_res.rects[0..step_res.rect_count]);

        const inp = cam_mod.CameraInput{
            .move_fwd = 1.0,
            .move_right = if (i % 2 == 0) @as(f32, 1.0) else -1.0,
            .jump = true,
            .pan_dx = 80.0,
            .pan_dy = -80.0,
        };
        _ = ctrl.update(&inp, 0.05);
        sub.enforceContainment(&ctrl);

        const fx = ctrl.seat_anchor.x + ctrl.scoot_offset.x;
        const fz = ctrl.seat_anchor.z + ctrl.scoot_offset.z;
        try std.testing.expectEqual(RidingCar.ew, sub.riding_car);
        try std.testing.expect(!ctrl.is_falling);
        try std.testing.expectApproxEqAbs(SUBWAY_FLOOR_Y, ctrl.floor_y, 1e-4);
        try std.testing.expect(fx >= sub.ew.pos - CAR_HALF_LEN - 1e-3 and fx <= sub.ew.pos + CAR_HALF_LEN + 1e-3);
        try std.testing.expect(fz >= EW_TRACK_Z - CAR_HALF_WID - 1e-3 and fz <= EW_TRACK_Z + CAR_HALF_WID + 1e-3);
    }

    // 2. Stop at Spaceport station with doors OPEN:
    //    Walking at the solid wall BESIDE the doorway (x = pos + 3.5) must NOT exit!
    sub.ew.pos = EW_STOPS_X[3];
    sub.ew.vel = 0.0;
    sub.ew.cur_stop = 3;
    sub.ew.target_stop = 3;
    sub.ew.doors_anim = 1.0;
    ctrl.fall_stun_sec = 0.0;
    ctrl.scoot_offset.x = (sub.ew.pos + 3.5) - ctrl.seat_anchor.x;
    ctrl.scoot_offset.z = (EW_TRACK_Z + CAR_HALF_WID) - ctrl.seat_anchor.z;
    ctrl.yaw = std.math.pi; // facing +Z (solid south wall away from center doors)
    for (0..15) |_| {
        const fx0 = ctrl.seat_anchor.x + ctrl.scoot_offset.x;
        const fz0 = ctrl.seat_anchor.z + ctrl.scoot_offset.z;
        const step_res = sub.step(m.Vec3.init(fx0, ctrl.seat_anchor.y, fz0), ctrl.floor_y, 0.05);
        ctrl.extra_count = step_res.rect_count;
        @memcpy(ctrl.extra_bounds[0..step_res.rect_count], step_res.rects[0..step_res.rect_count]);
        _ = ctrl.update(&.{ .move_fwd = 1.0 }, 0.05);
        sub.enforceContainment(&ctrl);
        try std.testing.expectEqual(RidingCar.ew, sub.riding_car);
        try std.testing.expect(ctrl.seat_anchor.z + ctrl.scoot_offset.z <= EW_TRACK_Z + CAR_HALF_WID + 1e-3);
    }

    // 3. Move in front of the open center doors (x = sub.ew.pos) and walk out (+Z) onto platform:
    //    Player cleanly exits the train car!
    ctrl.scoot_offset.x = sub.ew.pos - ctrl.seat_anchor.x;
    ctrl.scoot_offset.z = EW_TRACK_Z - ctrl.seat_anchor.z;
    for (0..25) |_| {
        const fx0 = ctrl.seat_anchor.x + ctrl.scoot_offset.x;
        const fz0 = ctrl.seat_anchor.z + ctrl.scoot_offset.z;
        const step_res = sub.step(m.Vec3.init(fx0, ctrl.seat_anchor.y, fz0), ctrl.floor_y, 0.05);
        ctrl.extra_count = step_res.rect_count;
        @memcpy(ctrl.extra_bounds[0..step_res.rect_count], step_res.rects[0..step_res.rect_count]);
        ctrl.extra_bounds[ctrl.extra_count] = .{ .min_x = 308.0, .max_x = 334.0, .min_z = -23.4, .max_z = -8.5, .y0 = SUBWAY_FLOOR_Y, .y1 = SUBWAY_FLOOR_Y };
        ctrl.extra_count += 1;
        _ = ctrl.update(&.{ .move_fwd = 1.0 }, 0.05);
        sub.enforceContainment(&ctrl);
    }
    try std.testing.expectEqual(RidingCar.none, sub.riding_car);
    try std.testing.expect(!ctrl.is_falling);
    try std.testing.expect(ctrl.seat_anchor.z + ctrl.scoot_offset.z > -23.3);
}

test "moving trains immediately kill pedestrians on the tracks while sparing platform and grade-separated riders" {
    // 1. EW train rushing through the East tunnel kills a player walking on the EW tracks at x = 90.0.
    var sub = SubwayState{};
    sub.ew.pos = 16.0;
    sub.ew.cur_stop = 1;
    sub.ew.target_stop = 2; // East Refinery (168.0)
    sub.ew.doors_anim = 0.0;
    sub.ew.dwell_sec = 0.0;

    var ew_killed = false;
    var ew_kill_speed: f32 = 0.0;
    const walker_on_tracks = m.Vec3.init(90.0, SUBWAY_FLOOR_Y + 1.58, EW_TRACK_Z);
    const walker_on_platform = m.Vec3.init(90.0, SUBWAY_FLOOR_Y + 1.58, -23.35);
    for (0..120) |_| {
        const sr = sub.step(walker_on_tracks, SUBWAY_FLOOR_Y, 0.05);
        // Platform edge (z = -23.35) must NEVER be struck by a passing train!
        const plat_hit = sub.checkMovingTrainHit(walker_on_platform, SUBWAY_FLOOR_Y, 0.05);
        try std.testing.expectEqual(RidingCar.none, plat_hit.line);
        if (sr.hit_by_train == .ew) {
            ew_killed = true;
            ew_kill_speed = sr.hit_speed;
            break;
        }
    }
    try std.testing.expect(ew_killed);
    try std.testing.expect(ew_kill_speed > 20.0);
    try std.testing.expectEqual(RidingCar.none, sub.riding_car);

    // 2. NS train rushing through the lower (-14m) tunnel kills a player on the NS tracks,
    //    while someone directly overhead on the Line A (-8m) level is completely untouched!
    var sub2 = SubwayState{};
    sub2.ns.pos = -168.0;
    sub2.ns.cur_stop = 0;
    sub2.ns.target_stop = 1; // Central Apron (-22.0)
    sub2.ns.doors_anim = 0.0;
    sub2.ns.dwell_sec = 0.0;

    var ns_killed = false;
    const walker_ns_tracks = m.Vec3.init(NS_TRACK_X, NS_SUBWAY_FLOOR_Y + 1.58, -90.0);
    const walker_ew_overpass = m.Vec3.init(NS_TRACK_X, SUBWAY_FLOOR_Y + 1.58, -90.0);
    for (0..120) |_| {
        const sr = sub2.step(walker_ns_tracks, NS_SUBWAY_FLOOR_Y, 0.05);
        const upper_hit = sub2.checkMovingTrainHit(walker_ew_overpass, SUBWAY_FLOOR_Y, 0.05);
        try std.testing.expectEqual(RidingCar.none, upper_hit.line);
        if (sr.hit_by_train == .ns) {
            ns_killed = true;
            break;
        }
    }
    try std.testing.expect(ns_killed);
    try std.testing.expectEqual(RidingCar.none, sub2.riding_car);
}

test "stopped train exterior hull blocks clipping through closed nose and walls" {
    var sub = SubwayState{};
    sub.ew.pos = 16.0;
    sub.ew.vel = 0.0;
    sub.ew.doors_anim = 0.0; // doors closed

    var ctrl = cam_mod.SeatedController{
        .seat_anchor = m.Vec3.init(16.0, SUBWAY_FLOOR_Y + 1.58, -23.35),
        .floor_y = SUBWAY_FLOOR_Y,
    };
    // Try walking straight north into closed doors from the platform
    ctrl.scoot_offset.z = (EW_TRACK_Z + CAR_OUTER_HALF_WID) - ctrl.seat_anchor.z;
    sub.enforceContainment(&ctrl);
    try std.testing.expectEqual(RidingCar.none, sub.riding_car);
    try std.testing.expect(ctrl.seat_anchor.z + ctrl.scoot_offset.z >= EW_TRACK_Z + CAR_OUTER_HALF_WID + 0.19);
}

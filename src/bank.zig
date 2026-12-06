//! Crew bank account: setup (name + PIN), unlock session, and fuel-purchase ledger.
//! Persisted through StateStore → save.zon (non-ephemeral floats).

const std = @import("std");
const state_mod = @import("scene/state.zig");
const vehicle = @import("vehicle.zig");

pub const CONFIGURED_VAR = "bank_configured";
pub const NAME_ID_VAR = "bank_name_id";
pub const PIN_VAR = "bank_pin";
pub const TXN_HEAD_VAR = "bank_txn_head";
pub const TXN_COUNT_VAR = "bank_txn_count";
pub const TOW_REQUEST_VAR = "qtp_tow_request";
pub const DRONE_FUEL_REQUEST_VAR = "qtp_drone_fuel_request";
pub const QUINCY_DRONE_AVAIL_VAR = "qtp_drone_fuel_avail";
pub const QUINCY_DRONE_BUSY_VAR = "qtp_drone_fuel_busy";

pub const MAX_TXNS: usize = 8;
pub const MAX_NAME_ID: i32 = 2;

pub const TxnKind = enum(u8) {
    none = 0,
    opening = 1,
    fuel_25 = 2,
    fuel_50 = 3,
    tow = 4,
    fuel_hose = 5,
    drone_fuel = 6,
    job_payout = 7,
};

pub const BankName = enum(u8) {
    orbital_credit = 0,
    tau9_commerce = 1,
    freeport_ledger = 2,

    pub fn label(self: BankName) []const u8 {
        return switch (self) {
            .orbital_credit => "ORBITAL CREDIT UNION",
            .tau9_commerce => "TAU-9 COMMERCE BANK",
            .freeport_ledger => "FREEPORT LEDGER",
        };
    }

    pub fn shortLabel(self: BankName) []const u8 {
        return switch (self) {
            .orbital_credit => "Orbital CU",
            .tau9_commerce => "Tau-9 Bank",
            .freeport_ledger => "Freeport",
        };
    }
};

pub fn txnKindLabel(kind: TxnKind) []const u8 {
    return switch (kind) {
        .none => "",
        .opening => "Account opened",
        .fuel_25 => "Fuel pack 25%",
        .fuel_50 => "Fuel pack 50%",
        .tow => "Emergency tow",
        .fuel_hose => "Bay fuel hose",
        .drone_fuel => "Emergency fuel drone",
        .job_payout => "Quincy job payout",
    };
}

fn txnAmtVar(i: usize) []const u8 {
    return switch (i) {
        0 => "bank_txn_0_amt",
        1 => "bank_txn_1_amt",
        2 => "bank_txn_2_amt",
        3 => "bank_txn_3_amt",
        4 => "bank_txn_4_amt",
        5 => "bank_txn_5_amt",
        6 => "bank_txn_6_amt",
        else => "bank_txn_7_amt",
    };
}

fn txnKindVar(i: usize) []const u8 {
    return switch (i) {
        0 => "bank_txn_0_kind",
        1 => "bank_txn_1_kind",
        2 => "bank_txn_2_kind",
        3 => "bank_txn_3_kind",
        4 => "bank_txn_4_kind",
        5 => "bank_txn_5_kind",
        6 => "bank_txn_6_kind",
        else => "bank_txn_7_kind",
    };
}

pub fn seedDefaults(state: *state_mod.StateStore) void {
    state.seedDefault(CONFIGURED_VAR, 0.0) catch {};
    state.seedDefault(NAME_ID_VAR, 0.0) catch {};
    state.seedDefault(PIN_VAR, 0.0) catch {};
    state.seedDefault(TXN_HEAD_VAR, 0.0) catch {};
    state.seedDefault(TXN_COUNT_VAR, 0.0) catch {};
    state.seedDefault(TOW_REQUEST_VAR, 0.0) catch {};
    state.seedDefault(DRONE_FUEL_REQUEST_VAR, 0.0) catch {};
    var i: usize = 0;
    while (i < MAX_TXNS) : (i += 1) {
        state.seedDefault(txnAmtVar(i), 0.0) catch {};
        state.seedDefault(txnKindVar(i), 0.0) catch {};
    }
}

pub fn isConfigured(state: *const state_mod.StateStore) bool {
    return state.getOrDefault(CONFIGURED_VAR, 0.0) >= 0.5;
}

pub fn nameId(state: *const state_mod.StateStore) i32 {
    return @intFromFloat(@min(@max(state.getOrDefault(NAME_ID_VAR, 0.0), 0.0), @as(f32, @floatFromInt(MAX_NAME_ID))));
}

pub fn bankName(state: *const state_mod.StateStore) BankName {
    return @enumFromInt(@as(u8, @intCast(nameId(state))));
}

pub fn storedPin(state: *const state_mod.StateStore) i32 {
    return @intFromFloat(@min(@max(state.getOrDefault(PIN_VAR, 0.0), 0.0), 9999.0));
}

pub fn creditsWhole(state: *const state_mod.StateStore) i32 {
    return @intFromFloat(@floor(state.getOrDefault(vehicle.CREDITS_VAR, vehicle.START_CREDITS) + 0.5));
}

/// First-time setup: choose bank brand + 4-digit PIN. Records an opening ledger line.
pub fn configure(state: *state_mod.StateStore, name: i32, pin: i32) bool {
    if (isConfigured(state)) return false;
    if (pin < 0 or pin > 9999) return false;
    const nid = @min(@max(name, 0), MAX_NAME_ID);
    state.setEx(NAME_ID_VAR, @floatFromInt(nid), true) catch return false;
    state.setEx(PIN_VAR, @floatFromInt(pin), true) catch return false;
    state.setEx(CONFIGURED_VAR, 1.0, true) catch return false;
    appendTxn(state, .opening, 0.0);
    return true;
}

pub fn checkPin(state: *const state_mod.StateStore, pin: i32) bool {
    if (!isConfigured(state)) return false;
    return storedPin(state) == pin;
}

pub fn appendTxn(state: *state_mod.StateStore, kind: TxnKind, amount: f32) void {
    if (kind == .none) return;
    var head: usize = @intFromFloat(@max(state.getOrDefault(TXN_HEAD_VAR, 0.0), 0.0));
    head = head % MAX_TXNS;
    state.setEx(txnKindVar(head), @floatFromInt(@intFromEnum(kind)), true) catch {};
    state.setEx(txnAmtVar(head), amount, true) catch {};
    head = (head + 1) % MAX_TXNS;
    state.setEx(TXN_HEAD_VAR, @floatFromInt(head), true) catch {};
    var count: f32 = state.getOrDefault(TXN_COUNT_VAR, 0.0) + 1.0;
    if (count > @as(f32, @floatFromInt(MAX_TXNS))) count = @floatFromInt(MAX_TXNS);
    state.setEx(TXN_COUNT_VAR, count, true) catch {};
}

pub const TxnView = struct {
    kind: TxnKind,
    amount: f32,
};

/// Newest-first transaction list (up to `out.len`).
pub fn recentTxns(state: *const state_mod.StateStore, out: []TxnView) usize {
    const count: usize = @intFromFloat(@min(state.getOrDefault(TXN_COUNT_VAR, 0.0), @as(f32, @floatFromInt(MAX_TXNS))));
    if (count == 0 or out.len == 0) return 0;
    var head: usize = @intFromFloat(@max(state.getOrDefault(TXN_HEAD_VAR, 0.0), 0.0));
    head = head % MAX_TXNS;
    const n = @min(count, out.len);
    var i: usize = 0;
    while (i < n) : (i += 1) {
        const idx = (head + MAX_TXNS - 1 - i) % MAX_TXNS;
        const k: u8 = @intFromFloat(@min(@max(state.getOrDefault(txnKindVar(idx), 0.0), 0.0), 255.0));
        const kind: TxnKind = if (k <= @intFromEnum(TxnKind.job_payout)) @enumFromInt(k) else .none;
        out[i] = .{
            .kind = kind,
            .amount = state.getOrDefault(txnAmtVar(idx), 0.0),
        };
    }
    return n;
}

/// Guest→host mailbox commands (written into tablet RAM by the bank app).
pub const MboxCmd = enum(u8) {
    none = 0,
    configure = 1, // a=name_id, b=pin
    unlock = 2, // a=pin
    lock = 3,
};

pub const Session = struct {
    unlocked: bool = false,

    pub fn processMbox(self: *Session, state: *state_mod.StateStore, cmd: u8, a: i32, b: i32) u8 {
        const mcmd: MboxCmd = if (cmd <= @intFromEnum(MboxCmd.lock)) @enumFromInt(cmd) else .none;
        return switch (mcmd) {
            .none => 0,
            .configure => blk: {
                if (configure(state, a, b)) {
                    self.unlocked = true;
                    break :blk 1;
                }
                break :blk 2;
            },
            .unlock => blk: {
                if (checkPin(state, a)) {
                    self.unlocked = true;
                    break :blk 1;
                }
                self.unlocked = false;
                break :blk 2;
            },
            .lock => blk: {
                self.unlocked = false;
                break :blk 1;
            },
        };
    }
};

test "bank configure pin and ledger" {
    const gpa = std.testing.allocator;
    var st = state_mod.StateStore.init(gpa);
    defer st.deinit();
    vehicle.seedEconomy(&st);
    seedDefaults(&st);

    try std.testing.expect(!isConfigured(&st));
    try std.testing.expect(configure(&st, 1, 4242));
    try std.testing.expect(isConfigured(&st));
    try std.testing.expect(checkPin(&st, 4242));
    try std.testing.expect(!checkPin(&st, 1111));
    try std.testing.expectEqual(@as(i32, 1), nameId(&st));

    appendTxn(&st, .fuel_25, -35.0);
    appendTxn(&st, .fuel_50, -60.0);
    appendTxn(&st, .drone_fuel, -45.0);
    var buf: [8]TxnView = undefined;
    const n = recentTxns(&st, &buf);
    try std.testing.expect(n >= 4);
    try std.testing.expectEqual(TxnKind.drone_fuel, buf[0].kind);
    try std.testing.expectApproxEqAbs(@as(f32, -45.0), buf[0].amount, 1e-4);
    try std.testing.expectEqual(TxnKind.fuel_50, buf[1].kind);
    try std.testing.expectEqual(TxnKind.fuel_25, buf[2].kind);
    try std.testing.expectEqual(TxnKind.opening, buf[3].kind);
}

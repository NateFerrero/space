//! Quincy's Trading Post freelance contract / job agency system.
//!
//! Players visit the downtown Quincy Job Agency (`quincy_int_job_agency.dfs`, Tile 0,0)
//! to pick from 8 recurring contracts around the city (audits, technical calibrations,
//! and 2-stop couriers). Accepting a contract sets a live beacon on the tablet Nav Map
//! and city HUD; completing the work pays credits into `credits` and logs a `job_payout`
//! entry in the crew bank ledger.

const std = @import("std");
const state_mod = @import("scene/state.zig");
const vehicle = @import("vehicle.zig");
const bank = @import("bank.zig");

pub const JOB_COUNT: usize = 8;

/// Downtown Job Agency doorway coordinates on Tile (0, 0), facing east onto Quincy Promenade.
pub const AGENCY_X: f32 = -7.62;
pub const AGENCY_Z: f32 = 30.20;

/// Cooldown before the same contract reposts on the agency board (seconds).
pub const JOB_COOLDOWN_SEC: f32 = 120.0;

pub const ACTIVE_JOB_VAR = "qtp_job_active";
pub const JOB_STAGE_VAR = "qtp_job_stage";
pub const JOB_FEAT_SNAP_VAR = "qtp_job_feat_snap";
pub const JOB_COMPLETED_VAR = "qtp_job_completed";
pub const JOB_HAS_ACTIVE_VAR = "qtp_job_has_active";

pub const JobKind = enum(u8) {
    /// Walk to one venue and run its console action.
    single_console = 0,
    /// On-site technician contract: cycle the venue fixture AND run its console action (either order).
    tech_calibrate = 1,
    /// 2-stop city courier: pick up at stop 1 console, then deliver to stop 2 console.
    courier = 2,
};

pub const JobDef = struct {
    id: u8, // 1..JOB_COUNT
    code: []const u8,
    title: []const u8,
    short_title: []const u8,
    district: []const u8,
    payout: u16,
    kind: JobKind,

    // Stop 1 (primary venue or courier pickup)
    stop1_x: f32,
    stop1_z: f32,
    stop1_name: []const u8,
    stop1_act_var: []const u8,
    stop1_step: []const u8,

    // Optional on-site fixture toggle for `.tech_calibrate`
    feat_var: []const u8,
    feat_name: []const u8,

    // Stop 2 (courier drop-off; empty for single-venue jobs)
    stop2_x: f32,
    stop2_z: f32,
    stop2_name: []const u8,
    stop2_act_var: []const u8,
    stop2_step: []const u8,

    /// Optional metro hint when the destination is far from Founder's Apron.
    transit_hint: []const u8,
};

pub const JOBS = [JOB_COUNT]JobDef{
    .{
        .id = 1,
        .code = "QTP-01",
        .title = "Customs Manifest Audit",
        .short_title = "CUSTOMS AUDIT",
        .district = "Downtown North (0,0)",
        .payout = 40,
        .kind = .single_console,
        .stop1_x = -7.8,
        .stop1_z = -30.2,
        .stop1_name = "FREEPORT CUSTOMS HALL",
        .stop1_act_var = "qtp_harbor_customs_act",
        .stop1_step = "Stamp Transit Manifest at Customs console",
        .feat_var = "",
        .feat_name = "",
        .stop2_x = 0.0,
        .stop2_z = 0.0,
        .stop2_name = "",
        .stop2_act_var = "",
        .stop2_step = "",
        .transit_hint = "",
    },
    .{
        .id = 2,
        .code = "QTP-02",
        .title = "Logic Bench Diagnostics",
        .short_title = "LOGIC BENCH",
        .district = "South Bazaar (0,1)",
        .payout = 55,
        .kind = .tech_calibrate,
        .stop1_x = -7.8,
        .stop1_z = 93.6,
        .stop1_name = "SOLDER & LOGIC SHOP",
        .stop1_act_var = "qtp_cyber_repair_act",
        .stop1_step = "Cycle Scope Calibrator & run ESR Sweep",
        .feat_var = "qtp_cyber_repair_feat",
        .feat_name = "Scope Calibrator",
        .stop2_x = 0.0,
        .stop2_z = 0.0,
        .stop2_name = "",
        .stop2_act_var = "",
        .stop2_step = "",
        .transit_hint = "Walk south along Quincy Promenade",
    },
    .{
        .id = 3,
        .code = "QTP-03",
        .title = "Saffron-to-Roastery Courier",
        .short_title = "SPICE COURIER",
        .district = "Grand Souk (0,1 -> 0,2)",
        .payout = 60,
        .kind = .courier,
        .stop1_x = 7.8,
        .stop1_z = 66.4,
        .stop1_name = "HOUSE OF SAFFRON",
        .stop1_act_var = "qtp_spice_caravanserai_act",
        .stop1_step = "Pick up spice tin at Saffron House console",
        .feat_var = "",
        .feat_name = "",
        .stop2_x = 7.8,
        .stop2_z = 146.4,
        .stop2_name = "PERIGEE ROASTERY",
        .stop2_act_var = "qtp_roastery_cafe_act",
        .stop2_step = "Deliver tin & cycle Roastery console",
        .transit_hint = "Line B Metro south or walk Promenade",
    },
    .{
        .id = 4,
        .code = "QTP-04",
        .title = "Hydroponics-to-Clinic Supply",
        .short_title = "CLINIC SUPPLY",
        .district = "SW Civic (-1,1)",
        .payout = 65,
        .kind = .courier,
        .stop1_x = -72.2,
        .stop1_z = 93.6,
        .stop1_name = "SW HYDROPONIC BAY",
        .stop1_act_var = "qtp_hydroponics_lab_act",
        .stop1_step = "Harvest bio-culture at Hydroponics console",
        .feat_var = "",
        .feat_name = "",
        .stop2_x = -72.2,
        .stop2_z = 66.4,
        .stop2_name = "FREEPORT MED-CLINIC",
        .stop2_act_var = "qtp_medbay_clinic_act",
        .stop2_step = "Deliver ampoules & run Med-Clinic scanner",
        .transit_hint = "Head SW toward Hydroponics & Clinic",
    },
    .{
        .id = 5,
        .code = "QTP-05",
        .title = "Cryo-Refinery Valve Trim",
        .short_title = "CRYO REFINERY",
        .district = "East Refinery (2,0)",
        .payout = 65,
        .kind = .tech_calibrate,
        .stop1_x = 146.4,
        .stop1_z = -7.8,
        .stop1_name = "CRYO-DEUTERIUM CTRL",
        .stop1_act_var = "qtp_refinery_control_act",
        .stop1_step = "Cycle Sight-Glass & Balance Feed Pressure",
        .feat_var = "qtp_refinery_control_feat",
        .feat_name = "Cryo Sight-Glass",
        .stop2_x = 0.0,
        .stop2_z = 0.0,
        .stop2_name = "",
        .stop2_act_var = "",
        .stop2_step = "",
        .transit_hint = "Line A Metro east -> Refinery Yard",
    },
    .{
        .id = 6,
        .code = "QTP-06",
        .title = "Dome Shield Capacitor Balance",
        .short_title = "DOME CAPACITOR",
        .district = "NE Power Grid (2,-1)",
        .payout = 70,
        .kind = .tech_calibrate,
        .stop1_x = 152.2,
        .stop1_z = -66.4,
        .stop1_name = "SHIELD CAPACITOR HALL",
        .stop1_act_var = "qtp_power_substation_act",
        .stop1_step = "Cycle Coil Core & Trim Phase Bank",
        .feat_var = "qtp_power_substation_feat",
        .feat_name = "Coil Core Glow",
        .stop2_x = 0.0,
        .stop2_z = 0.0,
        .stop2_name = "",
        .stop2_act_var = "",
        .stop2_step = "",
        .transit_hint = "Line A Metro east -> Refinery, walk N",
    },
    .{
        .id = 7,
        .code = "QTP-07",
        .title = "Subspace Tightbeam Sync",
        .short_title = "TIGHTBEAM SYNC",
        .district = "NW Guild Spires (-2,-1)",
        .payout = 75,
        .kind = .tech_calibrate,
        .stop1_x = -152.2,
        .stop1_z = -66.4,
        .stop1_name = "TIGHTBEAM ANNEX",
        .stop1_act_var = "qtp_comms_relay_act",
        .stop1_step = "Cycle Rack LEDs & Ping DEEP-89 Relay",
        .feat_var = "qtp_comms_relay_feat",
        .feat_name = "Rack Status LEDs",
        .stop2_x = 0.0,
        .stop2_z = 0.0,
        .stop2_name = "",
        .stop2_act_var = "",
        .stop2_step = "",
        .transit_hint = "Line A Metro west -> West Freehold, walk N",
    },
    .{
        .id = 8,
        .code = "QTP-08",
        .title = "Bonded Assay Vault Courier",
        .short_title = "ASSAY COURIER",
        .district = "Guilds -> Clearinghouse",
        .payout = 85,
        .kind = .courier,
        .stop1_x = -146.4,
        .stop1_z = -7.8,
        .stop1_name = "GUILD ASSAY LAB",
        .stop1_act_var = "qtp_assay_lab_act",
        .stop1_step = "Certify assay ledger at Assay Lab console",
        .feat_var = "",
        .feat_name = "",
        .stop2_x = 7.8,
        .stop2_z = -66.4,
        .stop2_name = "AERIES CLEARINGHOUSE",
        .stop2_act_var = "qtp_bank_clearinghouse_act",
        .stop2_step = "File bond at Clearinghouse console",
        .transit_hint = "Line A Metro west -> West Freehold",
    },
};

pub const BeaconInfo = struct {
    job_id: u8,
    x: f32,
    z: f32,
    venue_label: []const u8,
    job_short_title: []const u8,
    step_text: []const u8,
    transit_hint: []const u8,
    payout: u16,
    leg: u8, // 1 or 2
    total_legs: u8, // 1 or 2
};

pub const StepEventKind = enum(u8) {
    none = 0,
    accepted = 1,
    on_cooldown = 2,
    progress = 3,
    completed = 4,
};

pub const StepEvent = struct {
    kind: StepEventKind = .none,
    job_id: u8 = 0,
    payout: u16 = 0,
    cooldown_sec: u16 = 0,
    msg_buf: [140]u8 = @splat(0),
    msg_len: usize = 0,

    pub fn message(self: *const StepEvent) []const u8 {
        return self.msg_buf[0..self.msg_len];
    }

    fn setMsg(self: *StepEvent, comptime fmt: []const u8, args: anytype) void {
        const s = std.fmt.bufPrint(&self.msg_buf, fmt, args) catch "";
        self.msg_len = s.len;
    }
};

pub fn pickVarName(job_id: u8) []const u8 {
    return switch (job_id) {
        1 => "qtp_job_pick_1",
        2 => "qtp_job_pick_2",
        3 => "qtp_job_pick_3",
        4 => "qtp_job_pick_4",
        5 => "qtp_job_pick_5",
        6 => "qtp_job_pick_6",
        7 => "qtp_job_pick_7",
        else => "qtp_job_pick_8",
    };
}

pub fn cooldownVarName(job_id: u8) []const u8 {
    return switch (job_id) {
        1 => "qtp_job_cd_1",
        2 => "qtp_job_cd_2",
        3 => "qtp_job_cd_3",
        4 => "qtp_job_cd_4",
        5 => "qtp_job_cd_5",
        6 => "qtp_job_cd_6",
        7 => "qtp_job_cd_7",
        else => "qtp_job_cd_8",
    };
}

pub fn activeFlagVarName(job_id: u8) []const u8 {
    return switch (job_id) {
        1 => "qtp_job_is_1",
        2 => "qtp_job_is_2",
        3 => "qtp_job_is_3",
        4 => "qtp_job_is_4",
        5 => "qtp_job_is_5",
        6 => "qtp_job_is_6",
        7 => "qtp_job_is_7",
        else => "qtp_job_is_8",
    };
}

pub fn jobById(job_id: u8) ?*const JobDef {
    if (job_id < 1 or job_id > JOB_COUNT) return null;
    return &JOBS[job_id - 1];
}

pub fn seedDefaults(state: *state_mod.StateStore) void {
    state.seedDefault(ACTIVE_JOB_VAR, 0.0) catch {};
    state.seedDefault(JOB_STAGE_VAR, 0.0) catch {};
    state.seedDefault(JOB_FEAT_SNAP_VAR, 1.0) catch {};
    state.seedDefault(JOB_COMPLETED_VAR, 0.0) catch {};
    var i: u8 = 1;
    while (i <= JOB_COUNT) : (i += 1) {
        state.seedDefault(cooldownVarName(i), 0.0) catch {};
        state.setRuntime(pickVarName(i), 0.0, true) catch {};
    }
    publishRuntimeFlags(state);
}

pub fn activeJobId(state: *const state_mod.StateStore) u8 {
    const raw = state.getOrDefault(ACTIVE_JOB_VAR, 0.0);
    if (raw < 0.5 or raw > @as(f32, @floatFromInt(JOB_COUNT)) + 0.5) return 0;
    return @intFromFloat(@round(raw));
}

pub fn jobStage(state: *const state_mod.StateStore) u8 {
    const raw = state.getOrDefault(JOB_STAGE_VAR, 0.0);
    if (raw < 0.5) return 0;
    if (raw > 3.5) return 3;
    return @intFromFloat(@round(raw));
}

pub fn completedCount(state: *const state_mod.StateStore) u32 {
    return @intFromFloat(@max(state.getOrDefault(JOB_COMPLETED_VAR, 0.0), 0.0));
}

pub fn cooldownRemaining(state: *const state_mod.StateStore, job_id: u8) f32 {
    if (job_id < 1 or job_id > JOB_COUNT) return 0.0;
    return @max(state.getOrDefault(cooldownVarName(job_id), 0.0), 0.0);
}

pub fn publishRuntimeFlags(state: *state_mod.StateStore) void {
    const cur = activeJobId(state);
    state.setRuntime(JOB_HAS_ACTIVE_VAR, if (cur != 0) 1.0 else 0.0, true) catch {};
    var i: u8 = 1;
    while (i <= JOB_COUNT) : (i += 1) {
        state.setRuntime(activeFlagVarName(i), if (cur == i) 1.0 else 0.0, true) catch {};
    }
}

/// Accepts a job by ID (1..JOB_COUNT). Resets its trigger console var(s) and snapshots
/// any fixture toggle so fresh work at the destination is detected cleanly.
pub fn acceptJob(state: *state_mod.StateStore, job_id: u8) StepEvent {
    var ev = StepEvent{ .job_id = job_id };
    const job = jobById(job_id) orelse return ev;
    const cd = cooldownRemaining(state, job_id);
    if (cd >= 0.5) {
        ev.kind = .on_cooldown;
        ev.cooldown_sec = @intFromFloat(@ceil(cd));
        ev.setMsg("{s} is cooling down ({d}s left) — pick another contract", .{ job.title, ev.cooldown_sec });
        return ev;
    }

    state.setEx(ACTIVE_JOB_VAR, @floatFromInt(job.id), true) catch {};
    state.setEx(JOB_STAGE_VAR, 0.0, true) catch {};

    // Clear destination console action triggers so fresh execution counts.
    state.setEx(job.stop1_act_var, 0.0, true) catch {};
    if (job.stop2_act_var.len > 0) {
        state.setEx(job.stop2_act_var, 0.0, true) catch {};
    }
    if (job.feat_var.len > 0) {
        // Interior fixtures default to 1.0 (ON) until toggled.
        const snap = state.getOrDefault(job.feat_var, 1.0);
        state.setEx(JOB_FEAT_SNAP_VAR, snap, true) catch {};
    }

    publishRuntimeFlags(state);

    ev.kind = .accepted;
    ev.payout = job.payout;
    ev.setMsg("Accepted: {s} (+{d} cr) — Beacon set on Tablet Map -> {s}", .{
        job.title,
        job.payout,
        job.stop1_name,
    });
    return ev;
}

/// Returns the live waypoint beacon for the currently active job (if any).
pub fn activeBeacon(state: *const state_mod.StateStore) ?BeaconInfo {
    const jid = activeJobId(state);
    const job = jobById(jid) orelse return null;
    const stage = jobStage(state);

    return switch (job.kind) {
        .single_console => .{
            .job_id = job.id,
            .x = job.stop1_x,
            .z = job.stop1_z,
            .venue_label = job.stop1_name,
            .job_short_title = job.short_title,
            .step_text = job.stop1_step,
            .transit_hint = job.transit_hint,
            .payout = job.payout,
            .leg = 1,
            .total_legs = 1,
        },
        .tech_calibrate => blk: {
            const step_txt: []const u8 = if (stage == 1)
                "Now cycle the room fixture switch"
            else if (stage == 2)
                "Now run the diagnostic on the room console"
            else
                job.stop1_step;
            break :blk .{
                .job_id = job.id,
                .x = job.stop1_x,
                .z = job.stop1_z,
                .venue_label = job.stop1_name,
                .job_short_title = job.short_title,
                .step_text = step_txt,
                .transit_hint = job.transit_hint,
                .payout = job.payout,
                .leg = if (stage == 0) 1 else 2,
                .total_legs = 2,
            };
        },
        .courier => if (stage == 0) .{
            .job_id = job.id,
            .x = job.stop1_x,
            .z = job.stop1_z,
            .venue_label = job.stop1_name,
            .job_short_title = job.short_title,
            .step_text = job.stop1_step,
            .transit_hint = job.transit_hint,
            .payout = job.payout,
            .leg = 1,
            .total_legs = 2,
        } else .{
            .job_id = job.id,
            .x = job.stop2_x,
            .z = job.stop2_z,
            .venue_label = job.stop2_name,
            .job_short_title = job.short_title,
            .step_text = job.stop2_step,
            .transit_hint = "",
            .payout = job.payout,
            .leg = 2,
            .total_legs = 2,
        },
    };
}

fn finishJob(state: *state_mod.StateStore, job: *const JobDef) StepEvent {
    const payout_f: f32 = @floatFromInt(job.payout);
    const prev_cr = state.getOrDefault(vehicle.CREDITS_VAR, vehicle.START_CREDITS);
    const next_cr = prev_cr + payout_f;
    state.setEx(vehicle.CREDITS_VAR, next_cr, true) catch {};
    bank.appendTxn(state, .job_payout, payout_f);

    state.setEx(ACTIVE_JOB_VAR, 0.0, true) catch {};
    state.setEx(JOB_STAGE_VAR, 0.0, true) catch {};
    state.setEx(cooldownVarName(job.id), JOB_COOLDOWN_SEC, true) catch {};
    state.setEx(JOB_COMPLETED_VAR, @floatFromInt(completedCount(state) + 1), true) catch {};
    publishRuntimeFlags(state);

    var ev = StepEvent{
        .kind = .completed,
        .job_id = job.id,
        .payout = job.payout,
    };
    ev.setMsg("Job Paid: {s} (+{d} cr) — Balance: {d:.0} cr", .{
        job.title,
        job.payout,
        next_cr,
    });
    return ev;
}

/// Steps cooldown timers, handles agency terminal picks, and tracks live job completion.
pub fn step(state: *state_mod.StateStore, dt: f32) StepEvent {
    const clamped_dt = @min(@max(dt, 0.0), 1.0);

    // 1. Tick down per-job cooldowns so contracts repost over time.
    if (clamped_dt > 0.0) {
        var i: u8 = 1;
        while (i <= JOB_COUNT) : (i += 1) {
            const cname = cooldownVarName(i);
            const cur = state.getOrDefault(cname, 0.0);
            if (cur > 0.0) {
                const next = @max(cur - clamped_dt, 0.0);
                state.setEx(cname, next, true) catch {};
            }
        }
    }

    // 2. Check if the player selected a contract on the Job Agency terminal.
    {
        var i: u8 = 1;
        while (i <= JOB_COUNT) : (i += 1) {
            const pvar = pickVarName(i);
            if (state.get(pvar) >= 0.5) {
                state.setRuntime(pvar, 0.0, true) catch {};
                return acceptJob(state, i);
            }
        }
    }

    // 3. Evaluate progress/completion for the active job.
    const jid = activeJobId(state);
    const job = jobById(jid) orelse {
        publishRuntimeFlags(state);
        return .{};
    };
    const stage = jobStage(state);

    switch (job.kind) {
        .single_console => {
            if (state.get(job.stop1_act_var) >= 0.5) {
                return finishJob(state, job);
            }
        },
        .tech_calibrate => {
            var next_stage = stage;
            const console_now = state.get(job.stop1_act_var) >= 0.5;
            const feat_snap = state.getOrDefault(JOB_FEAT_SNAP_VAR, 1.0);
            const feat_now = state.getOrDefault(job.feat_var, feat_snap);
            const feat_cycled = @abs(feat_now - feat_snap) >= 0.5;

            if (console_now) next_stage |= 1;
            if (feat_cycled) next_stage |= 2;

            if (next_stage == 3) {
                return finishJob(state, job);
            }
            if (next_stage != stage) {
                state.setEx(JOB_STAGE_VAR, @floatFromInt(next_stage), true) catch {};
                var ev = StepEvent{ .kind = .progress, .job_id = job.id, .payout = job.payout };
                if (next_stage == 1) {
                    ev.setMsg("{s} (1/2) — Now cycle {s} to finish", .{ job.title, job.feat_name });
                } else {
                    ev.setMsg("{s} (1/2) — {s} cycled, now run the room console", .{ job.title, job.feat_name });
                }
                return ev;
            }
        },
        .courier => {
            if (stage == 0) {
                if (state.get(job.stop1_act_var) >= 0.5) {
                    state.setEx(JOB_STAGE_VAR, 1.0, true) catch {};
                    state.setEx(job.stop2_act_var, 0.0, true) catch {};
                    var ev = StepEvent{ .kind = .progress, .job_id = job.id, .payout = job.payout };
                    ev.setMsg("Pickup complete! Tablet beacon updated -> {s}", .{job.stop2_name});
                    return ev;
                }
            } else {
                if (state.get(job.stop2_act_var) >= 0.5) {
                    return finishJob(state, job);
                }
            }
        },
    }

    publishRuntimeFlags(state);
    return .{};
}

test "single-console job pays credits, logs bank txn, and enforces cooldown" {
    const gpa = std.testing.allocator;
    var st = state_mod.StateStore.init(gpa);
    defer st.deinit();
    vehicle.seedEconomy(&st);
    bank.seedDefaults(&st);
    seedDefaults(&st);

    // Pre-existing trigger var should be reset on accept so old work doesn't auto-complete.
    try st.setEx("qtp_harbor_customs_act", 1.0, true);
    const acc = acceptJob(&st, 1);
    try std.testing.expectEqual(StepEventKind.accepted, acc.kind);
    try std.testing.expectEqual(@as(u8, 1), activeJobId(&st));
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), st.get("qtp_harbor_customs_act"), 1e-5);

    const b = activeBeacon(&st) orelse return error.TestUnexpectedResult;
    try std.testing.expectEqualStrings("FREEPORT CUSTOMS HALL", b.venue_label);
    try std.testing.expectEqual(@as(u16, 40), b.payout);

    // Completing the console action awards +40 cr and puts job 1 on cooldown.
    try st.setEx("qtp_harbor_customs_act", 1.0, true);
    const done = step(&st, 0.05);
    try std.testing.expectEqual(StepEventKind.completed, done.kind);
    try std.testing.expectEqual(@as(u8, 0), activeJobId(&st));
    try std.testing.expectEqual(@as(u32, 1), completedCount(&st));
    try std.testing.expectApproxEqAbs(vehicle.START_CREDITS + 40.0, st.get(vehicle.CREDITS_VAR), 1e-4);
    try std.testing.expect(cooldownRemaining(&st, 1) > 100.0);

    // Bank ledger records the positive job payout.
    var txns: [4]bank.TxnView = undefined;
    const n = bank.recentTxns(&st, &txns);
    try std.testing.expect(n >= 1);
    try std.testing.expectEqual(bank.TxnKind.job_payout, txns[0].kind);
    try std.testing.expectApproxEqAbs(@as(f32, 40.0), txns[0].amount, 1e-4);

    // Re-accepting immediately reports cooldown; ticking down unlocks it again.
    const blocked = acceptJob(&st, 1);
    try std.testing.expectEqual(StepEventKind.on_cooldown, blocked.kind);
    var t: usize = 0;
    while (t < 130) : (t += 1) _ = step(&st, 1.0);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), cooldownRemaining(&st, 1), 1e-4);
    try std.testing.expectEqual(StepEventKind.accepted, acceptJob(&st, 1).kind);
}

test "tech calibration and 2-stop courier jobs advance beacon and pay out" {
    const gpa = std.testing.allocator;
    var st = state_mod.StateStore.init(gpa);
    defer st.deinit();
    vehicle.seedEconomy(&st);
    bank.seedDefaults(&st);
    seedDefaults(&st);

    // Job 2: tech_calibrate (Solder & Logic Shop, 55 cr)
    try st.setEx("qtp_cyber_repair_feat", 1.0, true);
    try std.testing.expectEqual(StepEventKind.accepted, acceptJob(&st, 2).kind);
    // Cycle fixture first -> progress (1/2)
    try st.setEx("qtp_cyber_repair_feat", 0.0, true);
    try std.testing.expectEqual(StepEventKind.progress, step(&st, 0.05).kind);
    try std.testing.expectEqual(@as(u8, 2), activeJobId(&st));
    // Run console action -> completed (+55 cr)
    try st.setEx("qtp_cyber_repair_act", 1.0, true);
    try std.testing.expectEqual(StepEventKind.completed, step(&st, 0.05).kind);
    try std.testing.expectApproxEqAbs(vehicle.START_CREDITS + 55.0, st.get(vehicle.CREDITS_VAR), 1e-4);

    // Job 3: 2-stop courier (Saffron House -> Perigee Roastery, 60 cr)
    try std.testing.expectEqual(StepEventKind.accepted, acceptJob(&st, 3).kind);
    const b1 = activeBeacon(&st) orelse return error.TestUnexpectedResult;
    try std.testing.expectEqualStrings("HOUSE OF SAFFRON", b1.venue_label);
    try std.testing.expectEqual(@as(u8, 1), b1.leg);

    try st.setEx("qtp_spice_caravanserai_act", 1.0, true);
    try std.testing.expectEqual(StepEventKind.progress, step(&st, 0.05).kind);
    const b2 = activeBeacon(&st) orelse return error.TestUnexpectedResult;
    try std.testing.expectEqualStrings("PERIGEE ROASTERY", b2.venue_label);
    try std.testing.expectEqual(@as(u8, 2), b2.leg);

    try st.setEx("qtp_roastery_cafe_act", 1.0, true);
    try std.testing.expectEqual(StepEventKind.completed, step(&st, 0.05).kind);
    try std.testing.expectApproxEqAbs(vehicle.START_CREDITS + 115.0, st.get(vehicle.CREDITS_VAR), 1e-4);
}

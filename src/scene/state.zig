const std = @import("std");
const Allocator = std.mem.Allocator;
const m = @import("../math.zig");

pub const StateVar = struct {
    name: []u8,
    target: f32 = 0.0,
    smooth: f32 = 0.0,
    impulse: f32 = 0.0,
    /// Engine-published runtime value (e.g. add-on link stage). Never written to `save.zon`.
    ephemeral: bool = false,
};

/// Persistent ship-wide interactive state store with smooth animation values
/// for driving 3D mechanical actuators, LEDs, screen states, and door protocols.
pub const StateStore = struct {
    pub const IMPULSE_DURATION: f32 = 0.24;

    gpa: Allocator,
    entries: std.ArrayList(StateVar) = .empty,

    pub fn init(gpa: Allocator) StateStore {
        return .{ .gpa = gpa };
    }

    pub fn deinit(self: *StateStore) void {
        for (self.entries.items) |e| {
            self.gpa.free(e.name);
        }
        self.entries.deinit(self.gpa);
    }

    pub fn clear(self: *StateStore) void {
        for (self.entries.items) |e| {
            self.gpa.free(e.name);
        }
        self.entries.clearRetainingCapacity();
    }

    pub fn lookupTarget(self: *const StateStore, name: []const u8) ?f32 {
        for (self.entries.items) |e| {
            if (std.mem.eql(u8, e.name, name)) return e.target;
        }
        return null;
    }

    pub fn get(self: *const StateStore, name: []const u8) f32 {
        return self.lookupTarget(name) orelse 0.0;
    }

    pub fn getOrDefault(self: *const StateStore, name: []const u8, default_val: f32) f32 {
        return self.lookupTarget(name) orelse default_val;
    }

    pub fn lookupSmooth(self: *const StateStore, name: []const u8) ?f32 {
        for (self.entries.items) |e| {
            if (std.mem.eql(u8, e.name, name)) return e.smooth;
        }
        return null;
    }

    pub fn lookupPullWave(self: *const StateStore, name: []const u8) ?f32 {
        for (self.entries.items) |e| {
            if (std.mem.eql(u8, e.name, name)) {
                if (e.impulse <= 0.0) return 0.0;
                const u = 1.0 - m.clamp(e.impulse, 0.0, 1.0);
                return @sin(u * std.math.pi);
            }
        }
        return null;
    }

    /// Looks up either `<name>` smooth value or `<base>_pull` tug wave for 3D pullchain animation.
    pub fn lookupVarOrPull(self: *const StateStore, name: []const u8) ?f32 {
        if (self.lookupSmooth(name)) |v| return v;
        if (std.mem.endsWith(u8, name, "_pull") and name.len > 5) {
            return self.lookupPullWave(name[0 .. name.len - 5]);
        }
        return null;
    }

    pub fn getSmooth(self: *const StateStore, name: []const u8) f32 {
        return self.lookupSmooth(name) orelse 0.0;
    }

    /// Seeds a default value (with `instant = true`) only if `name` is not yet present in the store.
    pub fn seedDefault(self: *StateStore, name: []const u8, val: f32) !void {
        if (name.len == 0 or self.lookupTarget(name) != null) return;
        try self.setEx(name, val, true);
    }

    pub fn setEx(self: *StateStore, name: []const u8, val: f32, instant: bool) !void {
        return self.setImpl(name, val, instant, false);
    }

    /// Like `setEx`, but marks the entry as engine-published runtime state that is not persisted.
    pub fn setRuntime(self: *StateStore, name: []const u8, val: f32, instant: bool) !void {
        return self.setImpl(name, val, instant, true);
    }

    fn setImpl(self: *StateStore, name: []const u8, val: f32, instant: bool, ephemeral: bool) !void {
        if (name.len == 0) return;
        for (self.entries.items) |*e| {
            if (std.mem.eql(u8, e.name, name)) {
                e.target = val;
                e.ephemeral = ephemeral;
                if (instant) e.smooth = val;
                return;
            }
        }
        const dup = try self.gpa.dupe(u8, name);
        errdefer self.gpa.free(dup);
        try self.entries.append(self.gpa, .{
            .name = dup,
            .target = val,
            .smooth = if (instant) val else 0.0,
            .ephemeral = ephemeral,
        });
    }

    pub fn set(self: *StateStore, name: []const u8, val: f32) !void {
        return self.setEx(name, val, false);
    }

    /// Mark an existing entry as runtime-only (not persisted, dropped on scene reset).
    pub fn markEphemeral(self: *StateStore, name: []const u8) void {
        for (self.entries.items) |*e| {
            if (std.mem.eql(u8, e.name, name)) {
                e.ephemeral = true;
                return;
            }
        }
    }

    /// Forget every runtime-only entry (link state, session-only toggles) — called when the scene changes.
    pub fn dropEphemeral(self: *StateStore) void {
        var i: usize = 0;
        while (i < self.entries.items.len) {
            if (self.entries.items[i].ephemeral) {
                const removed = self.entries.orderedRemove(i);
                self.gpa.free(removed.name);
            } else {
                i += 1;
            }
        }
    }

    pub fn triggerImpulse(self: *StateStore, name: []const u8) void {
        for (self.entries.items) |*e| {
            if (std.mem.eql(u8, e.name, name)) {
                e.impulse = 1.0;
                return;
            }
        }
    }

    pub fn toggleWithDefault(self: *StateStore, name: []const u8, default_val: f32) !f32 {
        try self.seedDefault(name, default_val);
        const next: f32 = if (self.get(name) >= 0.5) 0.0 else 1.0;
        try self.set(name, next);
        self.triggerImpulse(name);
        return next;
    }

    pub fn toggle(self: *StateStore, name: []const u8) !f32 {
        return self.toggleWithDefault(name, 0.0);
    }

    pub fn step(self: *StateStore, dt: f32) void {
        const clamped_dt = m.clamp(dt, 0.0, 0.25);
        const step_amt = clamped_dt * 1.95;
        const imp_step = m.clamp(dt, 0.0, 0.1) / IMPULSE_DURATION;
        for (self.entries.items) |*e| {
            if (e.smooth < e.target) {
                e.smooth = @min(e.target, e.smooth + step_amt);
            } else if (e.smooth > e.target) {
                e.smooth = @max(e.target, e.smooth - step_amt);
            }
            if (e.impulse > 0.0) {
                e.impulse = @max(0.0, e.impulse - imp_step);
            }
        }
    }

    /// Evaluates a condition string such as:
    /// - `""` -> true
    /// - `"atmos_equalized"` -> get("atmos_equalized") >= 0.5
    /// - `"!spine_unlocked"` -> get("spine_unlocked") < 0.5
    /// - `"atmos_equalized & harmonics_synced"` -> all `&` or `,`-separated terms must hold
    pub fn isSatisfied(self: *const StateStore, cond: []const u8) bool {
        const trimmed_all = std.mem.trim(u8, cond, " \t\r\n");
        if (trimmed_all.len == 0) return true;

        var it = std.mem.tokenizeAny(u8, trimmed_all, "&,");
        while (it.next()) |raw_term| {
            var term = std.mem.trim(u8, raw_term, " \t\r\n");
            if (term.len == 0) continue;
            var negated = false;
            if (term[0] == '!') {
                negated = true;
                term = std.mem.trim(u8, term[1..], " \t\r\n");
            }
            if (term.len == 0) continue;
            const active = self.get(term) >= 0.5;
            if (negated and active) return false;
            if (!negated and !active) return false;
        }
        return true;
    }
};

test "state store conditions, toggling, and smooth actuator interpolation" {
    var st = StateStore.init(std.testing.allocator);
    defer st.deinit();

    try std.testing.expect(st.isSatisfied(""));
    try std.testing.expect(st.isSatisfied("!atmos_equalized"));
    try std.testing.expect(!st.isSatisfied("atmos_equalized"));

    try st.set("atmos_equalized", 1.0);
    try std.testing.expect(st.isSatisfied("atmos_equalized"));
    try std.testing.expect(!st.isSatisfied("atmos_equalized & harmonics_synced"));
    try std.testing.expect(st.isSatisfied("atmos_equalized & !harmonics_synced"));

    // Smooth value starts at 0 and ramps cleanly to 1.0
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), st.getSmooth("atmos_equalized"), 1e-5);
    for (0..8) |_| st.step(0.10);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), st.getSmooth("atmos_equalized"), 1e-5);

    _ = try st.toggle("harmonics_synced");
    try std.testing.expect(st.isSatisfied("atmos_equalized & harmonics_synced"));
}

test "runtime entries are flagged ephemeral until a normal set promotes them" {
    var st = StateStore.init(std.testing.allocator);
    defer st.deinit();

    try st.setRuntime("lift_ready", 1.0, true);
    try std.testing.expect(st.entries.items[0].ephemeral);
    try std.testing.expect(st.isSatisfied("lift_ready"));
    try st.set("lift_ready", 0.0);
    try std.testing.expect(!st.entries.items[0].ephemeral);
}

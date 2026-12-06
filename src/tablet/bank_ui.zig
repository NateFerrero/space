//! Host-side AeriesOS Bank app painted onto the e-ink framebuffer.
//! Launched from the tablet launcher (AppId.bank); HOME returns via OS top-bar.

const std = @import("std");
const eink = @import("eink.zig");
const Col = eink.Col;
const bank = @import("../bank.zig");
const state_mod = @import("../scene/state.zig");
const vehicle = @import("../vehicle.zig");
const vm_mod = @import("vm.zig");

const Mode = enum(u8) {
    pick_name = 0,
    set_pin = 1,
    confirm_pin = 2,
    locked = 3,
    home = 4,
};

pub const BankUi = struct {
    mode: Mode = .pick_name,
    name_id: i32 = 0,
    pin_buf: i32 = 0,
    pin_len: u8 = 0,
    confirm_buf: i32 = 0,
    err_flash: u8 = 0,
    was_down: bool = false,
    active: bool = false,

    pub fn onEnter(self: *BankUi, state: *const state_mod.StateStore, session: *const bank.Session) void {
        self.pin_buf = 0;
        self.pin_len = 0;
        self.confirm_buf = 0;
        self.err_flash = 0;
        self.was_down = false;
        self.active = true;
        if (!bank.isConfigured(state)) {
            self.mode = .pick_name;
            self.name_id = 0;
        } else if (session.unlocked) {
            self.mode = .home;
            self.name_id = bank.nameId(state);
        } else {
            self.mode = .locked;
            self.name_id = bank.nameId(state);
        }
    }

    pub fn onLeave(self: *BankUi) void {
        self.active = false;
    }

    pub fn frame(
        self: *BankUi,
        disp: *eink.EinkDisplay,
        vm: *const vm_mod.AeriesVm,
        state: *state_mod.StateStore,
        session: *bank.Session,
        persist: *bool,
    ) void {
        if (self.err_flash > 0) self.err_flash -= 1;

        const mx = vm.ptr_x;
        const my = vm.ptr_y;
        const down = vm.ptr_down;
        const clicked = self.was_down and !down and mx >= 0 and my >= 20;
        self.was_down = down;

        disp.fillRect(0, 20, 360, 202, Col.white);
        disp.ditherRect(0, 20, 360, 202, Col.white, Col.silver, 1);

        if (clicked) {
            self.handleClicks(mx, my, state, session, persist);
        }

        switch (self.mode) {
            .pick_name => self.paintPickName(disp),
            .set_pin => self.paintPin(disp, "SET 4-DIGIT PIN"),
            .confirm_pin => self.paintPin(disp, "CONFIRM PIN"),
            .locked => self.paintPin(disp, "ENTER PIN TO UNLOCK"),
            .home => self.paintHome(disp, state),
        }
        // The VM draws its cursor before host-painted bank pages. Redraw it
        // last so bank controls never erase the pointer or leave a stale smear.
        if (mx >= 0 and my >= 0) {
            disp.drawCursor(mx, my, down);
        }
    }

    fn hit(x: i16, y: i16, rx: i32, ry: i32, rw: i32, rh: i32) bool {
        return x >= rx and x < rx + rw and y >= ry and y < ry + rh;
    }

    fn nameLabel(id: i32) []const u8 {
        return bank.BankName.label(@enumFromInt(@as(u8, @intCast(@min(@max(id, 0), bank.MAX_NAME_ID)))));
    }

    fn paintPickName(self: *BankUi, disp: *eink.EinkDisplay) void {
        disp.drawText(12, 28, "OPEN CREW BANK ACCOUNT", Col.black, 1);
        disp.drawText(12, 42, "Choose a freeport bank brand:", Col.dark, 1);

        const names = [_][]const u8{
            bank.BankName.orbital_credit.label(),
            bank.BankName.tau9_commerce.label(),
            bank.BankName.freeport_ledger.label(),
        };
        var i: i32 = 0;
        while (i < 3) : (i += 1) {
            const y: i32 = 58 + i * 42;
            const sel = self.name_id == i;
            disp.roundRect(14, y, 332, 36, 4, if (sel) Col.teal else Col.white, Col.black);
            disp.drawText(24, y + 12, names[@intCast(i)], if (sel) Col.white else Col.black, 1);
        }

        disp.roundRect(14, 192, 160, 22, 3, Col.black, Col.black);
        disp.drawText(48, 198, "CONTINUE >", Col.white, 1);
    }

    fn paintPinDots(self: *const BankUi, disp: *eink.EinkDisplay) void {
        var i: u8 = 0;
        while (i < 4) : (i += 1) {
            const x: i32 = 140 + @as(i32, @intCast(i)) * 22;
            const filled = i < self.pin_len;
            const col = if (self.err_flash > 0) Col.rust else if (filled) Col.black else Col.silver;
            disp.circle(x, 58, 7, col, Col.black);
        }
    }

    fn paintKeypad(disp: *eink.EinkDisplay) void {
        const labels = [_][]const u8{ "1", "2", "3", "4", "5", "6", "7", "8", "9", "CLR", "0", "OK" };
        var i: usize = 0;
        while (i < 12) : (i += 1) {
            const col_i: i32 = @intCast(i % 3);
            const row_i: i32 = @intCast(i / 3);
            const x = 78 + col_i * 70;
            const y = 78 + row_i * 34;
            const fill = if (i == 9 or i == 11) Col.silver else Col.white;
            disp.roundRect(x, y, 64, 30, 3, fill, Col.black);
            const tx = x + if (i == 9 or i == 11) @as(i32, 16) else 26;
            disp.drawText(tx, y + 10, labels[i], Col.black, 1);
        }
    }

    fn keypadHit(mx: i16, my: i16) ?u8 {
        var i: u8 = 0;
        while (i < 12) : (i += 1) {
            const col_i: i32 = @intCast(i % 3);
            const row_i: i32 = @intCast(i / 3);
            const x = 78 + col_i * 70;
            const y = 78 + row_i * 34;
            if (hit(mx, my, x, y, 64, 30)) return i;
        }
        return null;
    }

    fn paintPin(self: *BankUi, disp: *eink.EinkDisplay, title: []const u8) void {
        disp.drawText(12, 28, title, Col.black, 1);
        disp.drawText(12, 40, nameLabel(self.name_id), Col.dark, 1);
        self.paintPinDots(disp);
        paintKeypad(disp);
    }

    fn paintHome(self: *BankUi, disp: *eink.EinkDisplay, state: *const state_mod.StateStore) void {
        _ = self;
        const nm = bank.bankName(state);
        disp.drawText(12, 26, nm.label(), Col.black, 1);
        disp.drawText(12, 38, "AVAILABLE BALANCE", Col.dark, 1);

        var buf: [32]u8 = undefined;
        const cr = bank.creditsWhole(state);
        const bal = std.fmt.bufPrint(&buf, "{d} CR", .{cr}) catch "CR";
        disp.drawText(12, 50, bal, Col.black, 2);

        const fuel = state.getOrDefault(vehicle.FUEL_VAR, vehicle.START_FUEL);
        const on_quincy = state.getOrDefault(bank.QUINCY_DRONE_AVAIL_VAR, 0.0) >= 0.5;
        const drone_busy = state.getOrDefault(bank.QUINCY_DRONE_BUSY_VAR, 0.0) >= 0.5;
        var fbuf: [32]u8 = undefined;
        const fs = std.fmt.bufPrint(&fbuf, "Fuel {d:.0}%", .{fuel * 100.0}) catch "fuel";
        disp.drawText(214, 50, fs, if (fuel <= vehicle.LOW_FUEL) Col.rust else Col.mid, 1);
        if (on_quincy) {
            disp.drawText(214, 60, "QUINCY LINK", Col.teal, 1);
        }

        disp.fillRect(12, 72, 336, 1, Col.mid);
        disp.drawText(12, 77, "RECENT ACTIVITY", Col.black, 1);

        var txns: [3]bank.TxnView = undefined;
        const n = bank.recentTxns(state, &txns);
        var i: usize = 0;
        while (i < n) : (i += 1) {
            const y: i32 = 89 + @as(i32, @intCast(i)) * 13;
            disp.drawText(16, y, bank.txnKindLabel(txns[i].kind), Col.dark, 1);
            var abuf: [24]u8 = undefined;
            const amt = txns[i].amount;
            const as = if (@abs(amt) < 0.05)
                std.fmt.bufPrint(&abuf, "-", .{}) catch "-"
            else if (amt < 0)
                std.fmt.bufPrint(&abuf, "{d:.0} cr", .{amt}) catch "-"
            else
                std.fmt.bufPrint(&abuf, "+{d:.0} cr", .{amt}) catch "+";
            disp.drawText(254, y, as, if (amt < 0) Col.rust else Col.jade, 1);
        }
        if (n == 0) {
            disp.drawText(16, 94, "No transactions yet", Col.mid, 1);
        }

        disp.fillRect(12, 131, 336, 1, Col.mid);
        const drone_hdr_col = if (on_quincy and fuel <= 0.02)
            Col.rust
        else if (on_quincy)
            Col.teal
        else
            Col.dark;
        disp.drawText(12, 137, "QUINCY EMERGENCY FUEL DRONE", drone_hdr_col, 1);
        if (drone_busy) {
            disp.roundRect(12, 149, 336, 24, 3, Col.teal, Col.black);
            disp.drawText(54, 157, "DRONE EN ROUTE • REFUELING SKIFF", Col.white, 1);
        } else {
            const needs_fuel = fuel < 0.99;
            const can_emerg = on_quincy and needs_fuel and @as(f32, @floatFromInt(cr)) >= vehicle.DroneFuelTier.emergency_reserve.cost();
            const can_full = on_quincy and needs_fuel and @as(f32, @floatFromInt(cr)) >= vehicle.DroneFuelTier.full_tank.cost();
            disp.roundRect(12, 149, 164, 24, 3, if (can_emerg) Col.teal else Col.silver, Col.black);
            disp.drawText(22, 157, vehicle.DroneFuelTier.emergency_reserve.shortLabel(), if (can_emerg) Col.white else Col.dark, 1);
            disp.roundRect(184, 149, 164, 24, 3, if (can_full) Col.amber else Col.silver, Col.black);
            disp.drawText(194, 157, vehicle.DroneFuelTier.full_tank.shortLabel(), if (can_full) Col.black else Col.dark, 1);
        }

        disp.drawText(12, 179, "QTP TOW PROVIDERS • SPACE EMERGENCY", Col.black, 1);
        const providers = [_]vehicle.TowProvider{ .qtp_rescue, .orbital_recovery, .blue_comet };
        var provider_i: usize = 0;
        while (provider_i < providers.len) : (provider_i += 1) {
            const x: i32 = 12 + @as(i32, @intCast(provider_i)) * 112;
            disp.roundRect(x, 190, 106, 22, 3, Col.white, Col.black);
            disp.drawText(x + 5, 194, providers[provider_i].shortLabel(), Col.black, 1);
        }
    }

    fn pushDigit(self: *BankUi, d: i32) void {
        if (self.pin_len >= 4) return;
        self.pin_buf = self.pin_buf * 10 + d;
        self.pin_len += 1;
    }

    fn clearPin(self: *BankUi) void {
        self.pin_buf = 0;
        self.pin_len = 0;
    }

    fn handleClicks(
        self: *BankUi,
        mx: i16,
        my: i16,
        state: *state_mod.StateStore,
        session: *bank.Session,
        persist: *bool,
    ) void {
        switch (self.mode) {
            .pick_name => {
                var i: i32 = 0;
                while (i < 3) : (i += 1) {
                    const y: i32 = 58 + i * 42;
                    if (hit(mx, my, 14, y, 332, 36)) {
                        self.name_id = i;
                        return;
                    }
                }
                if (hit(mx, my, 14, 192, 160, 22)) {
                    self.clearPin();
                    self.mode = .set_pin;
                }
            },
            .set_pin, .confirm_pin, .locked => {
                if (keypadHit(mx, my)) |k| {
                    if (k == 9) {
                        self.clearPin();
                        return;
                    }
                    if (k == 11) {
                        self.submitPin(state, session, persist);
                        return;
                    }
                    const digit: i32 = if (k == 10) 0 else @as(i32, @intCast(k + 1));
                    self.pushDigit(digit);
                    if (self.pin_len == 4) self.submitPin(state, session, persist);
                }
            },
            .home => {
                if (hit(mx, my, 12, 149, 164, 24)) {
                    state.setEx(bank.DRONE_FUEL_REQUEST_VAR, @floatFromInt(@intFromEnum(vehicle.DroneFuelTier.emergency_reserve) + 1), true) catch {};
                    persist.* = true;
                    return;
                }
                if (hit(mx, my, 184, 149, 164, 24)) {
                    state.setEx(bank.DRONE_FUEL_REQUEST_VAR, @floatFromInt(@intFromEnum(vehicle.DroneFuelTier.full_tank) + 1), true) catch {};
                    persist.* = true;
                    return;
                }
                if (hit(mx, my, 12, 190, 106, 22)) {
                    state.setEx(bank.TOW_REQUEST_VAR, @floatFromInt(@intFromEnum(vehicle.TowProvider.qtp_rescue) + 1), true) catch {};
                    persist.* = true;
                    return;
                }
                if (hit(mx, my, 124, 190, 106, 22)) {
                    state.setEx(bank.TOW_REQUEST_VAR, @floatFromInt(@intFromEnum(vehicle.TowProvider.orbital_recovery) + 1), true) catch {};
                    persist.* = true;
                    return;
                }
                if (hit(mx, my, 236, 190, 106, 22)) {
                    state.setEx(bank.TOW_REQUEST_VAR, @floatFromInt(@intFromEnum(vehicle.TowProvider.blue_comet) + 1), true) catch {};
                    persist.* = true;
                    return;
                }
            },
        }
    }

    fn submitPin(self: *BankUi, state: *state_mod.StateStore, session: *bank.Session, persist: *bool) void {
        if (self.pin_len != 4) return;
        switch (self.mode) {
            .set_pin => {
                self.confirm_buf = self.pin_buf;
                self.clearPin();
                self.mode = .confirm_pin;
            },
            .confirm_pin => {
                if (self.pin_buf == self.confirm_buf) {
                    if (bank.configure(state, self.name_id, self.pin_buf)) {
                        session.unlocked = true;
                        self.mode = .home;
                        persist.* = true;
                    } else {
                        self.err_flash = 24;
                        self.clearPin();
                        self.mode = .set_pin;
                    }
                } else {
                    self.err_flash = 24;
                    self.clearPin();
                    self.mode = .set_pin;
                }
            },
            .locked => {
                if (bank.checkPin(state, self.pin_buf)) {
                    session.unlocked = true;
                    self.mode = .home;
                    self.clearPin();
                } else {
                    self.err_flash = 24;
                    self.clearPin();
                }
            },
            else => {},
        }
    }
};

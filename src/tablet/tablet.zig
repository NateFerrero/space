const std = @import("std");
const Allocator = std.mem.Allocator;
const m = @import("../math.zig");
const host = @import("../platform/host.zig");
const UiCtx = @import("../ui/core.zig").UiCtx;
const hashId = @import("../ui/core.zig").hashId;
const Rect = @import("../ui/draw.zig").Rect;
const FontAtlas = @import("../ui/font.zig").FontAtlas;

pub const eink = @import("eink.zig");
pub const vm_mod = @import("vm.zig");
pub const aeries_os = @import("aeries_os.zig");
pub const bank_ui_mod = @import("bank_ui.zig");
pub const map_ui_mod = @import("map_ui.zig");
const bank_mod = @import("../bank.zig");
const state_mod = @import("../scene/state.zig");

pub const CYCLES_PER_FRAME: u32 = 180_000;

pub const TabletAction = enum {
    none,
    entered_full_view,
    exited_full_view,
    dismissed,
    powered_off,
    powered_on,
    rebooted,
    volume_changed,
};

pub const Tablet = struct {
    gpa: Allocator,
    rom: aeries_os.BuiltRom,
    vm: vm_mod.AeriesVm = .{},

    loaded: bool = true,
    expanded: bool = false,
    screen_pressed_inside: bool = false,
    pointer_on_os: bool = false,
    hover_steady: f32 = 0.0,
    bank_ui: bank_ui_mod.BankUi = .{},
    map_ui: map_ui_mod.MapUi = .{},
    prev_app: u8 = 0,

    pub fn create(gpa: Allocator) !*Tablet {
        const rom = try aeries_os.compileRom(gpa);
        errdefer gpa.free(rom.bytes);

        const self = try gpa.create(Tablet);
        self.* = .{
            .gpa = gpa,
            .rom = rom,
        };
        self.vm.loadRomAndBoot(self.rom.bytes);
        return self;
    }

    pub fn destroy(self: *Tablet) void {
        const gpa = self.gpa;
        self.rom.deinit(gpa);
        gpa.destroy(self);
    }

    pub fn setLoaded(self: *Tablet, load: bool) void {
        if (load and !self.loaded) {
            self.loaded = true;
            self.expanded = false;
            if (!self.vm.powered) {
                self.vm.powerOn();
            }
        } else if (!load) {
            self.loaded = false;
            self.expanded = false;
            self.clearPointer();
        }
    }

    pub fn isControllingOs(self: *const Tablet) bool {
        return self.loaded and self.vm.powered and self.pointer_on_os;
    }

    pub fn clearPointer(self: *Tablet) void {
        self.pointer_on_os = false;
        self.screen_pressed_inside = false;
        self.hover_steady = 0.0;
        self.vm.setPointer(-1, -1, false, false, false);
    }

    fn updateScreenPointer(self: *Tablet, ui: *UiCtx, scr_r: Rect) bool {
        const mx = ui.input.mouse_x;
        const my = ui.input.mouse_y;
        const scr_id = hashId("tablet_eink_screen");

        if (self.vm.powered and scr_r.contains(mx, my)) {
            ui.wants_mouse = true;
            const u = m.clamp((mx - scr_r.x) / @max(scr_r.w, 1.0), 0.0, 0.9999);
            const v = m.clamp((my - scr_r.y) / @max(scr_r.h, 1.0), 0.0, 0.9999);
            const vx: i16 = @intFromFloat(@floor(u * @as(f32, @floatFromInt(eink.WIDTH))));
            const vy: i16 = @intFromFloat(@floor(v * @as(f32, @floatFromInt(eink.HEIGHT))));

            if (ui.input.mouse_pressed) {
                self.screen_pressed_inside = true;
                ui.active_id = scr_id;
            }
            const released = ui.input.mouse_released and self.screen_pressed_inside;
            if (ui.input.mouse_released) {
                self.screen_pressed_inside = false;
            }
            self.vm.setPointer(vx, vy, ui.input.mouse_down, ui.input.mouse_pressed, released);
            self.pointer_on_os = true;
            return true;
        } else {
            if (ui.input.mouse_released) {
                self.screen_pressed_inside = false;
            }
            self.vm.setPointer(-1, -1, false, false, false);
            self.pointer_on_os = false;
            return false;
        }
    }

    pub fn toggleLoaded(self: *Tablet) bool {
        self.setLoaded(!self.loaded);
        return self.loaded;
    }

    pub fn step(self: *Tablet, dt: f32) void {
        if (!self.loaded) return;
        self.vm.runFrame(dt, CYCLES_PER_FRAME);
    }

    /// After the VM frame: host-paint Bank when that app is active.
    /// Returns true when bank state should be persisted to disk.
    pub fn syncBank(
        self: *Tablet,
        state: *state_mod.StateStore,
        session: *bank_mod.Session,
    ) bool {
        if (!self.loaded or !self.vm.powered) return false;
        const app = self.vm.ram[self.rom.syms.g_app];
        var persist = false;
        if (app == @as(u8, @intCast(aeries_os.AppId.bank))) {
            if (self.prev_app != app or !self.bank_ui.active) {
                self.bank_ui.onEnter(state, session);
            }
            self.bank_ui.frame(&self.vm.display, &self.vm, state, session, &persist);
        } else if (self.prev_app == @as(u8, @intCast(aeries_os.AppId.bank))) {
            self.bank_ui.onLeave();
        }
        self.prev_app = app;
        return persist;
    }

    /// After the VM frame: host-paint Nav Map when that app is active.
    pub fn syncMap(self: *Tablet, snap: *const map_ui_mod.MapSnapshot) void {
        if (!self.loaded or !self.vm.powered) return;
        const app = self.vm.ram[self.rom.syms.g_app];
        if (app == @as(u8, @intCast(aeries_os.AppId.map))) {
            if (!self.map_ui.active) {
                self.map_ui.onEnter(snap);
            }
            self.map_ui.frame(&self.vm.display, &self.vm, snap);
        } else if (self.map_ui.active) {
            self.map_ui.onLeave();
        }
    }

    pub fn rgbaFrame(self: *Tablet) ?[]const u8 {
        if (!self.loaded) return null;
        return self.vm.display.presentToRgba();
    }

    pub fn handleKeyDown(self: *Tablet, key: host.Key, key_raw: i32, unicode: u32) bool {
        if (!self.loaded or !self.expanded) return false;
        if (key == .escape) {
            self.expanded = false;
            self.screen_pressed_inside = false;
            return true;
        }
        const kcode: u16 = if (key_raw >= 0 and key_raw <= 0xFFFF) @intCast(key_raw) else 0;
        self.vm.pushKey(kcode, unicode);
        return true;
    }

    fn hwButton(
        ui: *UiCtx,
        atlas: *const FontAtlas,
        id_str: []const u8,
        r: Rect,
        label: []const u8,
        bg_base: m.Vec4,
        bg_hover: m.Vec4,
        fg: m.Vec4,
        border_col: m.Vec4,
    ) bool {
        const id = hashId(id_str);
        const hovered = r.contains(ui.input.mouse_x, ui.input.mouse_y);
        if (hovered) {
            ui.wants_mouse = true;
            ui.hot_id = id;
            if (ui.input.mouse_pressed) {
                ui.active_id = id;
            }
        }
        const held = (ui.active_id == id and ui.input.mouse_down and hovered);
        const clicked = (ui.active_id == id and ui.input.mouse_released and hovered);

        const draw_r = if (held)
            Rect{ .x = r.x + 1.0, .y = r.y + 1.5, .w = r.w, .h = r.h }
        else
            r;

        // Tactile physical button shadow rim
        ui.dl.roundedRect(
            .{ .x = r.x + 2.0, .y = r.y + 2.5, .w = r.w, .h = r.h },
            m.Vec4.init(0.05, 0.055, 0.065, 0.92),
            ui.theme.px(7),
            m.Vec4{},
            0,
            0,
        );
        ui.dl.roundedRect(
            draw_r,
            if (hovered) bg_hover else bg_base,
            ui.theme.px(7),
            border_col,
            1.4,
            4.0,
        );
        ui.dl.textInRect(atlas, draw_r, ui.theme.px(11.0), label, fg, .center);
        return clicked;
    }

    pub fn drawUi(self: *Tablet, ui: *UiCtx, atlas: *const FontAtlas, anim_time: f32) TabletAction {
        if (!self.loaded) {
            self.clearPointer();
            return .none;
        }
        if (self.expanded) {
            return self.drawFullView(ui, atlas, anim_time);
        } else {
            return self.drawFloatingView(ui, atlas, anim_time);
        }
    }

    fn drawFloatingView(self: *Tablet, ui: *UiCtx, atlas: *const FontAtlas, anim_time: f32) TabletAction {
        const sc = ui.theme.scale;
        const margin = ui.theme.px(16);
        const hud_clearance = ui.theme.px(62);

        // Snap screen preview to crisp dimensions (240x160 at 1x scale -> exact 2:3 of 360x240)
        const scr_w = @round(240.0 * sc);
        const scr_h = @round(160.0 * sc);
        const pad_x = @round(12.0 * sc);
        const top_h = @round(26.0 * sc);
        const bot_h = @round(20.0 * sc);

        const card_w = scr_w + pad_x * 2.0;
        const card_h = scr_h + top_h + bot_h;
        const base_card = Rect{
            .x = @max(margin, ui.viewport_w - margin - card_w),
            .y = @max(margin, ui.viewport_h - hud_clearance - card_h),
            .w = card_w,
            .h = card_h,
        };
        const near_slate = base_card.inset(-@round(10.0 * sc)).contains(ui.input.mouse_x, ui.input.mouse_y);
        if (near_slate) {
            self.hover_steady = @min(1.0, self.hover_steady + 0.20);
        } else {
            self.hover_steady = @max(0.0, self.hover_steady - 0.08);
        }
        const bob = @round(@sin(anim_time * 2.1) * 4.0 * sc * (1.0 - self.hover_steady));

        const card = Rect{
            .x = base_card.x,
            .y = @max(margin, base_card.y + bob),
            .w = card_w,
            .h = card_h,
        };
        ui.registerSurface(card);

        // Expand & Dismiss mini-buttons in top-right of floating bezel
        const dis_w = @round(56.0 * sc);
        const exp_w = @round(52.0 * sc);
        const btn_h = @round(18.0 * sc);
        const btn_y = card.y + @round(4.0 * sc);
        const dis_r = Rect{
            .x = card.x + card.w - pad_x - dis_w,
            .y = btn_y,
            .w = dis_w,
            .h = btn_h,
        };
        const exp_r = Rect{
            .x = dis_r.x - @round(4.0 * sc) - exp_w,
            .y = btn_y,
            .w = exp_w,
            .h = btn_h,
        };
        const scr_r = Rect{
            .x = @round(card.x + pad_x),
            .y = @round(card.y + top_h),
            .w = scr_w,
            .h = scr_h,
        };

        const over_card = card.contains(ui.input.mouse_x, ui.input.mouse_y);
        const over_dismiss = dis_r.contains(ui.input.mouse_x, ui.input.mouse_y);
        const over_expand = exp_r.contains(ui.input.mouse_x, ui.input.mouse_y);
        const over_live_scr = self.vm.powered and scr_r.contains(ui.input.mouse_x, ui.input.mouse_y);
        const over_bezel = over_card and !over_dismiss and !over_expand and !over_live_scr;

        // Ambient zero-G hover glow under floating slate
        ui.dl.roundedRect(
            .{ .x = card.x + 3.0, .y = card.y + 7.0, .w = card.w, .h = card.h },
            m.Vec4.init(0.02, 0.025, 0.035, 0.55),
            ui.theme.px(14),
            m.Vec4{},
            0,
            18.0,
        );

        // Machined putty/titanium floating slate chassis
        const chassis_col = if (over_card and !over_dismiss)
            m.Vec4.init(0.70, 0.67, 0.60, 0.98)
        else
            m.Vec4.init(0.64, 0.61, 0.55, 0.97);
        const border_col = if (over_card and !over_dismiss)
            ui.theme.accent
        else
            m.Vec4.init(0.18, 0.19, 0.22, 0.95);

        ui.dl.roundedRect(
            card,
            chassis_col,
            ui.theme.px(12),
            border_col,
            if (over_card and !over_dismiss) 2.2 else 1.4,
            14.0,
        );

        // Power LED + Slate label
        const led_col = if (self.vm.powered)
            m.Vec4.init(0.20, 0.86, 0.42, 1.0)
        else
            m.Vec4.init(0.55, 0.22, 0.18, 1.0);
        ui.dl.circle(card.x + pad_x + ui.theme.px(5), card.y + top_h * 0.5, ui.theme.px(3.5), led_col, m.Vec4.init(0.1, 0.1, 0.1, 0.8), 1.0);
        ui.dl.text(
            atlas,
            card.x + pad_x + ui.theme.px(13),
            card.y + ui.theme.px(6.5),
            ui.theme.px(10.2),
            "AERIES SLATE",
            m.Vec4.init(0.12, 0.12, 0.14, 1.0),
        );

        // Expand & Dismiss buttons on floating slate bezel
        if (hwButton(
            ui,
            atlas,
            "flt_tab_expand",
            exp_r,
            "Expand",
            m.Vec4.init(0.20, 0.24, 0.29, 0.95),
            m.Vec4.init(0.26, 0.52, 0.62, 0.98),
            m.Vec4.init(0.95, 0.94, 0.90, 1.0),
            m.Vec4.init(0.10, 0.10, 0.12, 0.9),
        )) {
            self.expanded = true;
            self.screen_pressed_inside = false;
            return .entered_full_view;
        }

        if (hwButton(
            ui,
            atlas,
            "flt_tab_dismiss",
            dis_r,
            "Dismiss",
            m.Vec4.init(0.22, 0.23, 0.26, 0.95),
            m.Vec4.init(0.78, 0.26, 0.22, 0.98),
            m.Vec4.init(0.95, 0.94, 0.90, 1.0),
            m.Vec4.init(0.10, 0.10, 0.12, 0.9),
        )) {
            self.setLoaded(false);
            return .dismissed;
        }

        // Recessed dark bezel & live 5-level E-Ink display
        ui.dl.roundedRect(
            .{ .x = scr_r.x - 2.0, .y = scr_r.y - 2.0, .w = scr_r.w + 4.0, .h = scr_r.h + 4.0 },
            m.Vec4.init(0.09, 0.10, 0.12, 1.0),
            ui.theme.px(4),
            m.Vec4{},
            0,
            0,
        );
        ui.dl.imageRect(scr_r, 0.0, m.Vec4.init(1, 1, 1, 1));

        const on_os = self.updateScreenPointer(ui, scr_r);

        // Bottom prompt strip on floating chassis
        const footer_r = Rect{
            .x = card.x + pad_x,
            .y = scr_r.y + scr_r.h + ui.theme.px(2),
            .w = scr_w,
            .h = bot_h - ui.theme.px(3),
        };
        const hint = if (on_os)
            "AeriesOS Active • Bezel for Full View"
        else if (over_bezel or over_expand)
            "Click to Open Full Tablet >>"
        else
            "Click Slate Bezel for Full View";
        ui.dl.textInRect(
            atlas,
            footer_r,
            ui.theme.px(9.8),
            hint,
            if (over_bezel or over_expand or on_os) m.Vec4.init(0.08, 0.08, 0.10, 1.0) else m.Vec4.init(0.22, 0.22, 0.24, 0.95),
            .center,
        );

        // Handle click on floating bezel (or powered-off screen) -> enter Full Tablet View!
        const body_id = hashId("flt_tablet_body");
        if (over_bezel) {
            ui.hot_id = body_id;
            if (ui.input.mouse_pressed) {
                ui.active_id = body_id;
            }
        }
        if (ui.active_id == body_id and ui.input.mouse_released and over_bezel) {
            self.expanded = true;
            self.screen_pressed_inside = false;
            return .entered_full_view;
        }

        return .none;
    }

    fn drawFullView(self: *Tablet, ui: *UiCtx, atlas: *const FontAtlas, anim_time: f32) TabletAction {
        _ = anim_time;
        var action: TabletAction = .none;
        const vw = ui.viewport_w;
        const vh = ui.viewport_h;
        ui.registerSurface(.{ .x = 0, .y = 0, .w = vw, .h = vh });

        // Dimmed workstation backdrop
        ui.dl.roundedRect(
            .{ .x = 0, .y = 0, .w = vw, .h = vh },
            m.Vec4.init(0.025, 0.03, 0.042, 0.74),
            0,
            m.Vec4{},
            0,
            0,
        );

        const sc = ui.theme.scale;
        const rail_w = @round(134.0 * sc);
        const bezel_pad = @round(22.0 * sc);
        const top_bezel = @round(36.0 * sc);
        const bot_bezel = @round(30.0 * sc);

        // Choose crisp integer scale (2x = 720x480 or 3x = 1080x720) when viewport permits
        const max_scr_w = @max(vw - bezel_pad * 2.0 - rail_w - ui.theme.px(56), 360.0);
        const max_scr_h = @max(vh - top_bezel - bot_bezel - ui.theme.px(56), 240.0);
        const raw_scale = @min(max_scr_w / 360.0, max_scr_h / 240.0);
        const px_scale = if (raw_scale >= 2.0) @floor(raw_scale) else @max(raw_scale, 1.0);

        const scr_w = @round(360.0 * px_scale);
        const scr_h = @round(240.0 * px_scale);

        const body_w = scr_w + bezel_pad * 2.0;
        const body_h = scr_h + top_bezel + bot_bezel;
        const total_w = body_w + rail_w + @round(10.0 * sc);

        const body_r = Rect{
            .x = @round((vw - total_w) * 0.5),
            .y = @round((vh - body_h) * 0.5),
            .w = body_w,
            .h = body_h,
        };
        const scr_r = Rect{
            .x = @round(body_r.x + bezel_pad),
            .y = @round(body_r.y + top_bezel),
            .w = scr_w,
            .h = scr_h,
        };

        // Hardware control side-pod physically attached to right side of tablet chassis
        const rail_r = Rect{
            .x = body_r.x + body_r.w + @round(8.0 * sc),
            .y = body_r.y + @round(14.0 * sc),
            .w = rail_w,
            .h = body_r.h - @round(28.0 * sc),
        };

        // Metallic bridge tabs connecting tablet chassis to hardware control pod
        ui.dl.roundedRect(
            .{ .x = body_r.x + body_r.w - 6.0, .y = rail_r.y + ui.theme.px(28), .w = 20.0, .h = ui.theme.px(36) },
            m.Vec4.init(0.32, 0.34, 0.38, 1.0),
            2.0,
            m.Vec4{},
            0,
            0,
        );
        ui.dl.roundedRect(
            .{ .x = body_r.x + body_r.w - 6.0, .y = rail_r.y + rail_r.h - ui.theme.px(64), .w = 20.0, .h = ui.theme.px(36) },
            m.Vec4.init(0.32, 0.34, 0.38, 1.0),
            2.0,
            m.Vec4{},
            0,
            0,
        );

        // Main Retro-Putty / Brushed Slate Chassis
        ui.dl.roundedRect(
            body_r,
            m.Vec4.init(0.68, 0.65, 0.58, 1.0),
            ui.theme.px(16),
            m.Vec4.init(0.16, 0.17, 0.20, 1.0),
            2.0,
            26.0,
        );
        // Inner machined chamfer line
        ui.dl.roundedRect(
            body_r.inset(ui.theme.px(5)),
            m.Vec4.init(0, 0, 0, 0),
            ui.theme.px(12),
            m.Vec4.init(0.84, 0.81, 0.75, 0.55),
            1.0,
            0,
        );

        // 4 Corner hex screws on physical bezel
        const screw_off = ui.theme.px(12);
        const screws = [4][2]f32{
            .{ body_r.x + screw_off, body_r.y + screw_off },
            .{ body_r.x + body_r.w - screw_off, body_r.y + screw_off },
            .{ body_r.x + screw_off, body_r.y + body_r.h - screw_off },
            .{ body_r.x + body_r.w - screw_off, body_r.y + body_r.h - screw_off },
        };
        for (screws) |sp| {
            ui.dl.circle(sp[0], sp[1], ui.theme.px(3.5), m.Vec4.init(0.30, 0.31, 0.35, 1.0), m.Vec4.init(0.12, 0.12, 0.14, 1.0), 1.0);
        }

        // Top bezel silkscreen + Power Status LED
        const led_col = if (self.vm.powered)
            m.Vec4.init(0.18, 0.88, 0.44, 1.0)
        else
            m.Vec4.init(0.42, 0.16, 0.14, 1.0);
        ui.dl.circle(scr_r.x + ui.theme.px(8), body_r.y + top_bezel * 0.52, ui.theme.px(4.2), led_col, m.Vec4.init(0.10, 0.10, 0.12, 1.0), 1.0);
        ui.dl.text(
            atlas,
            scr_r.x + ui.theme.px(18),
            body_r.y + ui.theme.px(11),
            ui.theme.px(12.0),
            "AERIES SLATE  //  AeriesOS Light Edition",
            m.Vec4.init(0.13, 0.13, 0.15, 1.0),
        );
        ui.dl.text(
            atlas,
            scr_r.x + scr_w - ui.theme.px(178),
            body_r.y + ui.theme.px(12),
            ui.theme.px(10.2),
            "5-LVL RGB E-INK • AVM-32",
            m.Vec4.init(0.28, 0.28, 0.30, 1.0),
        );

        // Recessed matte charcoal e-ink screen gasket + 360x240 display surface
        ui.dl.roundedRect(
            .{ .x = scr_r.x - 4.0, .y = scr_r.y - 4.0, .w = scr_r.w + 8.0, .h = scr_r.h + 8.0 },
            m.Vec4.init(0.10, 0.11, 0.13, 1.0),
            ui.theme.px(5),
            m.Vec4.init(0.04, 0.04, 0.05, 1.0),
            1.5,
            0,
        );
        ui.dl.imageRect(scr_r, 0.0, m.Vec4.init(1, 1, 1, 1));

        // Bottom bezel speaker grille slots + model plate
        ui.dl.text(
            atlas,
            scr_r.x,
            scr_r.y + scr_r.h + ui.theme.px(8),
            ui.theme.px(10.0),
            "MODEL AP-125  •  0/25/50/75/100% SPECTRUM  •  ESC TO FLOAT",
            m.Vec4.init(0.26, 0.26, 0.28, 1.0),
        );
        for (0..6) |gi| {
            const gx = scr_r.x + scr_r.w - ui.theme.px(58) + @as(f32, @floatFromInt(gi)) * ui.theme.px(9);
            const gy = scr_r.y + scr_r.h + ui.theme.px(10);
            ui.dl.roundedRect(
                .{ .x = gx, .y = gy, .w = ui.theme.px(4), .h = ui.theme.px(10) },
                m.Vec4.init(0.18, 0.19, 0.22, 1.0),
                ui.theme.px(2),
                m.Vec4{},
                0,
                0,
            );
        }

        // =====================================================================
        // Right Hardware Controls Module (Power Off/On, Reboot, Vol +, Vol -)
        // =====================================================================
        ui.dl.roundedRect(
            rail_r,
            m.Vec4.init(0.15, 0.16, 0.185, 0.98),
            ui.theme.px(12),
            m.Vec4.init(0.42, 0.44, 0.48, 0.65),
            1.5,
            18.0,
        );

        const rx = rail_r.x + ui.theme.px(12);
        const rw = rail_r.w - ui.theme.px(24);
        var ry = rail_r.y + ui.theme.px(14);

        ui.dl.text(atlas, rx, ry, ui.theme.px(10.2), "HARDWARE", ui.theme.accent);
        ry += ui.theme.px(13);
        ui.dl.text(atlas, rx, ry, ui.theme.px(9.5), "CONTROLS", ui.theme.text_muted);
        ry += ui.theme.px(20);

        // 1. Hardware Power Button (Power Off / Power On)
        const pwr_r = Rect{ .x = rx, .y = ry, .w = rw, .h = ui.theme.px(38) };
        const pwr_label = if (self.vm.powered) "Power Off" else "Power On";
        const pwr_bg = if (self.vm.powered)
            m.Vec4.init(0.76, 0.25, 0.18, 1.0)
        else
            m.Vec4.init(0.18, 0.62, 0.34, 1.0);
        const pwr_hov = if (self.vm.powered)
            m.Vec4.init(0.88, 0.32, 0.24, 1.0)
        else
            m.Vec4.init(0.24, 0.74, 0.42, 1.0);
        if (hwButton(
            ui,
            atlas,
            "hw_tablet_power",
            pwr_r,
            pwr_label,
            pwr_bg,
            pwr_hov,
            m.Vec4.init(0.98, 0.97, 0.95, 1.0),
            m.Vec4.init(0.98, 0.85, 0.75, 0.45),
        )) {
            if (self.vm.powered) {
                self.vm.powerOff();
                action = .powered_off;
            } else {
                self.vm.powerOn();
                action = .powered_on;
            }
        }
        ry += ui.theme.px(48);

        // 2. Hardware Reboot Button
        const reb_r = Rect{ .x = rx, .y = ry, .w = rw, .h = ui.theme.px(36) };
        if (hwButton(
            ui,
            atlas,
            "hw_tablet_reboot",
            reb_r,
            "Reboot VM",
            m.Vec4.init(0.82, 0.56, 0.20, 1.0),
            m.Vec4.init(0.92, 0.66, 0.28, 1.0),
            m.Vec4.init(0.10, 0.08, 0.06, 1.0),
            m.Vec4.init(1.0, 0.90, 0.70, 0.50),
        )) {
            self.vm.reboot();
            action = .rebooted;
        }
        ry += ui.theme.px(48);

        // Hardware Volume Section
        ui.dl.line(rx, ry, rx + rw, ry, 1.0, ui.theme.divider);
        ry += ui.theme.px(10);

        var vol_lbl_buf: [32]u8 = undefined;
        const vol_lbl = if (self.vm.hw_volume == 0)
            "VOL: MUTE"
        else
            (std.fmt.bufPrint(&vol_lbl_buf, "VOL: {d}%", .{self.vm.hw_volume}) catch "VOL");
        ui.dl.text(atlas, rx, ry, ui.theme.px(10.5), vol_lbl, ui.theme.text);
        ry += ui.theme.px(16);

        // Physical 10-LED hardware volume meter on side pod
        const seg_gap = ui.theme.px(2);
        const seg_w = (rw - seg_gap * 9.0) / 10.0;
        for (0..10) |si| {
            const lit = self.vm.hw_volume > si * 10;
            const scol = if (lit)
                m.Vec4.init(0.24, 0.82, 0.88, 1.0)
            else
                m.Vec4.init(0.24, 0.25, 0.29, 1.0);
            ui.dl.roundedRect(
                .{
                    .x = rx + @as(f32, @floatFromInt(si)) * (seg_w + seg_gap),
                    .y = ry,
                    .w = seg_w,
                    .h = ui.theme.px(7),
                },
                scol,
                ui.theme.px(1.5),
                m.Vec4{},
                0,
                0,
            );
        }
        ry += ui.theme.px(16);

        // 3. Hardware Volume Up (VOL +)
        const vup_r = Rect{ .x = rx, .y = ry, .w = rw, .h = ui.theme.px(36) };
        if (hwButton(
            ui,
            atlas,
            "hw_tablet_vol_up",
            vup_r,
            "Vol +",
            m.Vec4.init(0.26, 0.28, 0.33, 1.0),
            m.Vec4.init(0.34, 0.37, 0.44, 1.0),
            ui.theme.text,
            m.Vec4.init(0.75, 0.80, 0.88, 0.35),
        )) {
            self.vm.volumeUp();
            action = .volume_changed;
        }
        ry += ui.theme.px(42);

        // 4. Hardware Volume Down (VOL -)
        const vdn_r = Rect{ .x = rx, .y = ry, .w = rw, .h = ui.theme.px(36) };
        if (hwButton(
            ui,
            atlas,
            "hw_tablet_vol_dn",
            vdn_r,
            "Vol -",
            m.Vec4.init(0.26, 0.28, 0.33, 1.0),
            m.Vec4.init(0.34, 0.37, 0.44, 1.0),
            ui.theme.text,
            m.Vec4.init(0.75, 0.80, 0.88, 0.35),
        )) {
            self.vm.volumeDown();
            action = .volume_changed;
        }

        // Bottom of Hardware Pod: Minimize to Floating & Dismiss Tablet
        const bot_btn_h = ui.theme.px(30);
        const dis_r = Rect{
            .x = rx,
            .y = rail_r.y + rail_r.h - ui.theme.px(12) - bot_btn_h,
            .w = rw,
            .h = bot_btn_h,
        };
        const flt_r = Rect{
            .x = rx,
            .y = dis_r.y - ui.theme.px(8) - bot_btn_h,
            .w = rw,
            .h = bot_btn_h,
        };

        if (hwButton(
            ui,
            atlas,
            "hw_tablet_float",
            flt_r,
            "Float View",
            m.Vec4.init(0.22, 0.23, 0.27, 1.0),
            m.Vec4.init(0.30, 0.32, 0.38, 1.0),
            ui.theme.text,
            ui.theme.border,
        )) {
            self.expanded = false;
            self.screen_pressed_inside = false;
            return .exited_full_view;
        }

        if (hwButton(
            ui,
            atlas,
            "hw_tablet_dismiss",
            dis_r,
            "Dismiss Pad",
            m.Vec4.init(0.22, 0.14, 0.14, 1.0),
            m.Vec4.init(0.68, 0.22, 0.20, 1.0),
            ui.theme.text,
            ui.theme.border,
        )) {
            self.setLoaded(false);
            return .dismissed;
        }

        // =====================================================================
        // Map Pointer Input onto the 360x240 E-Ink VM Touchscreen
        // =====================================================================
        const mx = ui.input.mouse_x;
        const my = ui.input.mouse_y;
        if (!self.updateScreenPointer(ui, scr_r)) {
            // Clicking outside both the tablet chassis and hardware pod returns to Floating View
            if (ui.input.mouse_pressed and !scr_r.contains(mx, my) and !body_r.contains(mx, my) and !rail_r.contains(mx, my)) {
                self.expanded = false;
                self.clearPointer();
                return .exited_full_view;
            }
        }

        return action;
    }
};

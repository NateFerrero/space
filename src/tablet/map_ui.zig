//! Host-side AeriesOS Nav Map app painted onto the e-ink framebuffer.
//! Launched from the tablet launcher (AppId.map); HOME returns via OS top-bar.
//! Displays per-level station schematics (Decks A, B, C), Tau-9 space, and
//! Quincy's Trading Post, marking both the player (with heading) and the Skiff.

const std = @import("std");
const eink = @import("eink.zig");
const Col = eink.Col;
const vm_mod = @import("vm.zig");

pub const MapId = enum(u8) {
    deck_a = 0,
    deck_b = 1,
    deck_c = 2,
    tau9 = 3,
    quincy = 4,

    pub fn shortLabel(self: MapId) []const u8 {
        return switch (self) {
            .deck_a => "DK-A",
            .deck_b => "DK-B",
            .deck_c => "DK-C",
            .tau9 => "TAU9",
            .quincy => "QUINCY",
        };
    }

    pub fn title(self: MapId) []const u8 {
        return switch (self) {
            .deck_a => "DEEP-89 // DECK A",
            .deck_b => "DEEP-89 // DECK B",
            .deck_c => "DEEP-89 // DECK C",
            .tau9 => "TAU-9 // SPACE",
            .quincy => "QUINCY TRADING POST",
        };
    }

    pub fn bit(self: MapId) u8 {
        return @as(u8, 1) << @intCast(@intFromEnum(self));
    }
};

pub const ShipLocation = enum(u8) {
    deck_b = 0,
    tau9 = 1,
    quincy = 2,

    pub fn mapId(self: ShipLocation) MapId {
        return switch (self) {
            .deck_b => .deck_b,
            .tau9 => .tau9,
            .quincy => .quincy,
        };
    }

    pub fn shortLabel(self: ShipLocation) []const u8 {
        return switch (self) {
            .deck_b => "Bay 02",
            .tau9 => "Tau-9",
            .quincy => "Apron",
        };
    }
};

pub const WalkRect = struct {
    min_x: f32,
    max_x: f32,
    min_z: f32,
    max_z: f32,
};

pub const MapSnapshot = struct {
    current_map: MapId = .deck_b,
    zone_label: [32]u8 = @splat(0),
    zone_label_len: u8 = 0,
    player_x: f32 = 0.0,
    player_z: f32 = 0.0,
    player_yaw_deg: f32 = 0.0,
    active_room_id: u8 = 0,

    ship_loc: ShipLocation = .deck_b,
    ship_x: f32 = 8.64,
    ship_z: f32 = 0.0,

    available_mask: u8 = (1 << @intFromEnum(MapId.deck_b)),
    /// Per-MapId bitmask of visited rooms (room `id` -> bit `1 << id`).
    visited_rooms: [5]u16 = .{ 0x0003, 0x0001, 0x0001, 0x0001, 0x0001 },

    live_rects: [64]WalkRect = undefined,
    live_rect_count: usize = 0,
    quincy_tile_x: i32 = 0,
    quincy_tile_y: i32 = 0,
    quincy_loaded_tiles: u64 = 0,
    sub_ew_x: f32 = 16.0,
    sub_ns_z: f32 = -22.0,
    player_underground: bool = false,
    /// Quincy ground/subway destination selected from the Nav Map route chips.
    qtp_route: u8 = 0,
    sub_ew_eta_min: f32 = 0.0,
    sub_ns_eta_min: f32 = 0.0,
    sub_ew_stop: u8 = 1,
    sub_ns_stop: u8 = 1,

    /// Active Quincy Job Agency contract beacon (plotted on the Quincy map).
    job_active: bool = false,
    job_beacon_x: f32 = 0.0,
    job_beacon_z: f32 = 0.0,
    job_payout: u16 = 0,
    job_label: [36]u8 = @splat(0),
    job_label_len: u8 = 0,

    pub fn setZoneLabel(self: *MapSnapshot, s: []const u8) void {
        const n = @min(s.len, self.zone_label.len);
        @memcpy(self.zone_label[0..n], s[0..n]);
        self.zone_label_len = @intCast(n);
    }

    pub fn zoneLabelSlice(self: *const MapSnapshot) []const u8 {
        return self.zone_label[0..self.zone_label_len];
    }

    pub fn setJobLabel(self: *MapSnapshot, s: []const u8) void {
        const n = @min(s.len, self.job_label.len);
        @memcpy(self.job_label[0..n], s[0..n]);
        self.job_label_len = @intCast(n);
    }

    pub fn jobLabelSlice(self: *const MapSnapshot) []const u8 {
        return self.job_label[0..self.job_label_len];
    }
};

const RoomBox = struct {
    id: u8,
    label: []const u8,
    min_x: f32,
    max_x: f32,
    min_z: f32,
    max_z: f32,
};

const DECK_B_ROOMS = [_]RoomBox{
    .{ .id = 0, .label = "BAY 04", .min_x = -5.45, .max_x = -1.05, .min_z = 10.30, .max_z = 15.20 },
    .{ .id = 1, .label = "CORR", .min_x = -1.05, .max_x = 1.05, .min_z = 2.65, .max_z = 13.40 },
    .{ .id = 2, .label = "CABIN", .min_x = -7.67, .max_x = -1.05, .min_z = 4.50, .max_z = 6.10 },
    .{ .id = 3, .label = "BULKHD", .min_x = -1.85, .max_x = 1.75, .min_z = -2.45, .max_z = 2.65 },
    .{ .id = 4, .label = "LIFT", .min_x = 1.75, .max_x = 5.19, .min_z = -2.95, .max_z = -1.25 },
    .{ .id = 5, .label = "CARGO 02", .min_x = 1.75, .max_x = 14.44, .min_z = -2.10, .max_z = 2.10 },
};

const DECK_C_ROOMS = [_]RoomBox{
    .{ .id = 0, .label = "SPINE", .min_x = -1.80, .max_x = 1.80, .min_z = -4.30, .max_z = 4.55 },
    .{ .id = 1, .label = "BRIDGE", .min_x = -3.35, .max_x = 3.35, .min_z = -11.60, .max_z = -4.30 },
    .{ .id = 2, .label = "CHARTS", .min_x = 3.35, .max_x = 6.75, .min_z = -9.80, .max_z = -6.50 },
};

const DECK_A_ROOMS = [_]RoomBox{
    .{ .id = 0, .label = "LIFT", .min_x = -0.85, .max_x = 0.85, .min_z = -1.95, .max_z = 0.00 },
    .{ .id = 1, .label = "LOBBY", .min_x = -3.10, .max_x = 3.10, .min_z = 0.00, .max_z = 7.80 },
    .{ .id = 2, .label = "ENG LAB", .min_x = -14.50, .max_x = -4.50, .min_z = 1.50, .max_z = 9.50 },
    .{ .id = 3, .label = "CARGO", .min_x = 4.50, .max_x = 15.50, .min_z = 1.00, .max_z = 10.50 },
    .{ .id = 4, .label = "STORAGE", .min_x = 4.50, .max_x = 15.50, .min_z = -7.00, .max_z = 1.00 },
    .{ .id = 5, .label = "FAB BAY", .min_x = -14.50, .max_x = -4.50, .min_z = -6.50, .max_z = 1.50 },
    .{ .id = 6, .label = "SERVERS", .min_x = -14.50, .max_x = -4.50, .min_z = 9.50, .max_z = 17.50 },
    .{ .id = 7, .label = "GARDEN", .min_x = -6.50, .max_x = 6.50, .min_z = 11.50, .max_z = 23.50 },
};

const DECK_A_HALLS = [_]RoomBox{
    .{ .id = 0, .label = "WEST HALL 3M", .min_x = -4.50, .max_x = -3.10, .min_z = 3.50, .max_z = 6.70 },
    .{ .id = 1, .label = "EAST HALL 3M", .min_x = 3.10, .max_x = 4.50, .min_z = 3.50, .max_z = 6.70 },
    .{ .id = 2, .label = "NORTH HALL 3M", .min_x = -1.60, .max_x = 1.60, .min_z = 7.80, .max_z = 11.50 },
};

const CANVAS_X: i32 = 0;
const CANVAS_Y: i32 = 56;
const CANVAS_W: i32 = 360;
const CANVAS_H: i32 = 166;
const CANVAS_CX: f32 = @as(f32, CANVAS_X) + @as(f32, CANVAS_W) * 0.5;
const CANVAS_CY: f32 = @as(f32, CANVAS_Y) + @as(f32, CANVAS_H) * 0.5;

pub const MapUi = struct {
    viewed_map: MapId = .deck_b,
    cam_x: f32 = 3.5,
    cam_z: f32 = 6.0,
    /// Pixels per world meter
    px_per_m: f32 = 7.0,
    follow_player: bool = true,
    active: bool = false,
    requested_qtp_route: u8 = 0,

    was_down: bool = false,
    dragging: bool = false,
    drag_start_x: i16 = 0,
    drag_start_y: i16 = 0,
    drag_cam_x: f32 = 0.0,
    drag_cam_z: f32 = 0.0,

    pub fn onEnter(self: *MapUi, snap: *const MapSnapshot) void {
        self.active = true;
        self.was_down = false;
        self.dragging = false;
        self.focusHere(snap, false);
    }

    pub fn onLeave(self: *MapUi) void {
        self.active = false;
        self.dragging = false;
    }

    pub fn takeQtpRouteRequest(self: *MapUi) ?u8 {
        if (self.requested_qtp_route == 0) return null;
        const route = self.requested_qtp_route;
        self.requested_qtp_route = 0;
        return route;
    }

    pub fn focusHere(self: *MapUi, snap: *const MapSnapshot, zoomed: bool) void {
        self.viewed_map = snap.current_map;
        if (zoomed) {
            self.cam_x = snap.player_x;
            self.cam_z = snap.player_z;
            self.px_per_m = focusZoomFor(snap.current_map);
            self.follow_player = true;
        } else {
            self.fitMap(snap.current_map);
            self.follow_player = false;
        }
    }

    pub fn fitMap(self: *MapUi, map_id: MapId) void {
        self.viewed_map = map_id;
        self.follow_player = false;
        switch (map_id) {
            .deck_a => {
                self.cam_x = 0.5;
                self.cam_z = 8.2;
                self.px_per_m = 4.8;
            },
            .deck_b => {
                self.cam_x = 3.5;
                self.cam_z = 6.0;
                self.px_per_m = 7.2;
            },
            .deck_c => {
                self.cam_x = 1.6;
                self.cam_z = -3.5;
                self.px_per_m = 8.2;
            },
            .tau9 => {
                self.cam_x = 67.5;
                self.cam_z = -260.0;
                self.px_per_m = 0.22;
            },
            .quincy => {
                self.cam_x = 180.0;
                self.cam_z = 0.0;
                self.px_per_m = 0.28;
            },
        }
    }

    fn focusZoomFor(map_id: MapId) f32 {
        return switch (map_id) {
            .deck_a => 11.0,
            .deck_b => 16.0,
            .deck_c => 16.0,
            .tau9 => 0.75,
            .quincy => 2.6,
        };
    }

    fn minZoomFor(map_id: MapId) f32 {
        return switch (map_id) {
            .deck_a => 2.5,
            .deck_b, .deck_c => 3.5,
            .tau9 => 0.14,
            .quincy => 0.20,
        };
    }

    fn maxZoomFor(map_id: MapId) f32 {
        return switch (map_id) {
            .deck_a, .deck_b, .deck_c => 36.0,
            .tau9 => 3.0,
            .quincy => 10.0,
        };
    }

    pub fn frame(
        self: *MapUi,
        disp: *eink.EinkDisplay,
        vm: *const vm_mod.AeriesVm,
        snap: *const MapSnapshot,
    ) void {
        // Ensure viewed_map is still valid in available_mask; fall back to current_map.
        if ((snap.available_mask & self.viewed_map.bit()) == 0) {
            self.fitMap(snap.current_map);
        }

        const mx = vm.ptr_x;
        const my = vm.ptr_y;
        const down = vm.ptr_down;
        const pressed = down and !self.was_down and mx >= 0 and my >= 20;
        const released = !down and self.was_down and mx >= 0 and my >= 20;

        if (pressed) {
            if (my >= CANVAS_Y and my < CANVAS_Y + CANVAS_H) {
                self.dragging = true;
                self.drag_start_x = mx;
                self.drag_start_y = my;
                self.drag_cam_x = self.cam_x;
                self.drag_cam_z = self.cam_z;
            }
        }

        if (down and self.dragging) {
            const dx = mx - self.drag_start_x;
            const dy = my - self.drag_start_y;
            if (@abs(dx) > 2 or @abs(dy) > 2) {
                self.follow_player = false;
                self.cam_x = self.drag_cam_x - @as(f32, @floatFromInt(dx)) / self.px_per_m;
                self.cam_z = self.drag_cam_z - @as(f32, @floatFromInt(dy)) / self.px_per_m;
            }
        }

        if (released) {
            const was_drag = self.dragging and (@abs(mx - self.drag_start_x) > 3 or @abs(my - self.drag_start_y) > 3);
            self.dragging = false;
            if (!was_drag) {
                self.handleClick(mx, my, snap);
            }
        } else if (!down) {
            self.dragging = false;
        }
        self.was_down = down;

        if (self.follow_player and self.viewed_map == snap.current_map) {
            self.cam_x = snap.player_x;
            self.cam_z = snap.player_z;
        }

        // Paint full app area below the 20px OS top bar
        disp.fillRect(0, 20, 360, 220, Col.white);

        self.paintHeader(disp, snap);
        self.paintTabs(disp, snap);
        self.paintCanvas(disp, snap);
        if (self.viewed_map == .quincy) self.paintQtpRouteTabs(disp, snap);
        self.paintFooter(disp, snap);

        if (mx >= 0 and my >= 20) {
            disp.drawCursor(mx, my, down);
        }
    }

    fn hit(x: i16, y: i16, rx: i32, ry: i32, rw: i32, rh: i32) bool {
        return x >= rx and x < rx + rw and y >= ry and y < ry + rh;
    }

    fn handleClick(self: *MapUi, mx: i16, my: i16, snap: *const MapSnapshot) void {
        // Header buttons (y = 21..37)
        if (hit(mx, my, 188, 21, 48, 16)) {
            // HERE: switch back to current location map & zoom to player
            self.focusHere(snap, true);
            return;
        }
        if (hit(mx, my, 240, 21, 34, 16)) {
            // FIT: fit entire viewed map
            self.fitMap(self.viewed_map);
            return;
        }
        if (hit(mx, my, 278, 21, 20, 16)) {
            // Zoom out
            self.px_per_m = @max(self.px_per_m * 0.68, minZoomFor(self.viewed_map));
            return;
        }
        if (hit(mx, my, 302, 21, 20, 16)) {
            // Zoom in
            self.px_per_m = @min(self.px_per_m * 1.45, maxZoomFor(self.viewed_map));
            return;
        }
        if (self.viewed_map == .quincy and my >= 58 and my < 77) {
            const route = qtpRouteAtX(mx);
            if (route != 0) {
                self.requested_qtp_route = route;
                if (route == 6 and snap.job_active) {
                    const bx = self.worldToScreenX(snap.job_beacon_x);
                    const by = self.worldToScreenY(snap.job_beacon_z);
                    if (bx < CANVAS_X + 14 or bx > CANVAS_X + CANVAS_W - 14 or by < CANVAS_Y + 24 or by > CANVAS_Y + CANVAS_H - 44) {
                        self.follow_player = false;
                        self.cam_x = (snap.player_x + snap.job_beacon_x) * 0.5;
                        self.cam_z = (snap.player_z + snap.job_beacon_z) * 0.5;
                        const span = @max(@abs(snap.job_beacon_x - snap.player_x) + 80.0, @abs(snap.job_beacon_z - snap.player_z) + 80.0);
                        self.px_per_m = @min(@max(140.0 / span, minZoomFor(.quincy)), 2.2);
                    }
                }
                return;
            }
        }
        // Map switcher tabs (y = 39..55)
        var tab_x: i32 = 4;
        const all_maps = [_]MapId{ .deck_a, .deck_b, .deck_c, .tau9, .quincy };
        for (all_maps) |mid| {
            if ((snap.available_mask & mid.bit()) == 0) continue;
            const w: i32 = 68;
            if (hit(mx, my, tab_x, 39, w, 16)) {
                self.fitMap(mid);
                return;
            }
            tab_x += w + 3;
        }
    }

    fn qtpRouteAtX(mx: i16) u8 {
        const x: i32 = mx;
        if (x >= 4 and x < 60) return 1;
        if (x >= 63 and x < 119) return 2;
        if (x >= 122 and x < 178) return 3;
        if (x >= 181 and x < 237) return 4;
        if (x >= 240 and x < 296) return 5;
        if (x >= 299 and x < 356) return 6;
        return 0;
    }

    fn paintQtpRouteTabs(_: *const MapUi, disp: *eink.EinkDisplay, snap: *const MapSnapshot) void {
        const labels = [_][]const u8{ "METRO", "HANGAR", "FUEL", "CTRL", "AGENCY", "JOB" };
        const starts = [_]i32{ 4, 63, 122, 181, 240, 299 };
        disp.fillRect(0, 57, 360, 20, Col.cream);
        for (labels, 0..) |label, i| {
            const route: u8 = @intCast(i + 1);
            const selected = snap.qtp_route == route;
            const is_job_live = (route == 6 and snap.job_active);
            const bg: u8 = if (selected)
                (if (is_job_live) Col.jade else Col.teal)
            else if (is_job_live)
                Col.amber
            else
                Col.white;
            const fg: u8 = if (selected) Col.white else Col.black;
            const x = starts[i];
            disp.roundRect(x, 58, 56, 17, 2, bg, Col.black);
            disp.drawText(x + 4, 63, label, fg, 1);
            if (is_job_live and !selected) {
                disp.circle(x + 48, 66, 2, Col.jade, Col.black);
            }
        }
    }

    fn paintHeader(self: *const MapUi, disp: *eink.EinkDisplay, snap: *const MapSnapshot) void {
        disp.fillRect(0, 20, 360, 18, Col.cream);
        disp.fillRect(0, 37, 360, 1, Col.black);

        const is_cur = (self.viewed_map == snap.current_map);
        if (is_cur) {
            disp.circle(10, 29, 3, Col.teal, Col.black);
        } else {
            disp.circle(10, 29, 3, Col.silver, Col.black);
        }
        disp.drawText(18, 25, self.viewed_map.title(), Col.black, 1);

        // [HERE] button: bright teal if viewing another map or panned away
        const here_active = !is_cur or !self.follow_player;
        disp.roundRect(188, 21, 48, 16, 2, if (here_active) Col.teal else Col.silver, Col.black);
        disp.drawText(198, 25, "HERE", if (here_active) Col.white else Col.black, 1);

        // [FIT]
        disp.roundRect(240, 21, 34, 16, 2, Col.white, Col.black);
        disp.drawText(246, 25, "FIT", Col.black, 1);

        // [-] [+]
        disp.roundRect(278, 21, 20, 16, 2, Col.white, Col.black);
        disp.drawText(285, 25, "-", Col.black, 1);
        disp.roundRect(302, 21, 20, 16, 2, Col.white, Col.black);
        disp.drawText(309, 25, "+", Col.black, 1);

        // North indicator
        disp.drawText(328, 25, "N^", Col.dark, 1);
    }

    fn paintTabs(self: *const MapUi, disp: *eink.EinkDisplay, snap: *const MapSnapshot) void {
        disp.fillRect(0, 38, 360, 18, Col.silver);
        disp.fillRect(0, 55, 360, 1, Col.black);

        var tab_x: i32 = 4;
        const all_maps = [_]MapId{ .deck_a, .deck_b, .deck_c, .tau9, .quincy };
        for (all_maps) |mid| {
            if ((snap.available_mask & mid.bit()) == 0) continue;
            const w: i32 = 68;
            const is_viewed = (mid == self.viewed_map);
            const is_here = (mid == snap.current_map);
            const has_ship = (mid == snap.ship_loc.mapId());

            const bg: u8 = if (is_viewed)
                Col.white
            else if (is_here)
                Col.mint_soft
            else
                Col.cream;

            disp.roundRect(tab_x, 39, w, 16, 2, bg, Col.black);
            if (is_viewed) {
                // Erase bottom border to join canvas
                disp.fillRect(tab_x + 1, 54, w - 2, 2, Col.white);
            }

            // Current-location highlight pip on the left
            var tx = tab_x + 5;
            if (is_here) {
                disp.circle(tab_x + 6, 47, 2, Col.teal, Col.black);
                tx = tab_x + 11;
            }
            disp.drawText(tx, 43, mid.shortLabel(), Col.black, 1);

            // Ship pip on the right
            if (has_ship) {
                disp.fillRect(tab_x + w - 9, 44, 5, 5, Col.amber);
                disp.strokeRect(tab_x + w - 9, 44, 5, 5, Col.black);
            }

            tab_x += w + 3;
        }
    }

    fn worldToScreenX(self: *const MapUi, wx: f32) i32 {
        return @intFromFloat(@round(CANVAS_CX + (wx - self.cam_x) * self.px_per_m));
    }

    fn worldToScreenY(self: *const MapUi, wz: f32) i32 {
        return @intFromFloat(@round(CANVAS_CY + (wz - self.cam_z) * self.px_per_m));
    }

    fn clipFillRect(disp: *eink.EinkDisplay, x: i32, y: i32, w: i32, h: i32, col: u8) void {
        const x0 = @max(x, CANVAS_X);
        const y0 = @max(y, CANVAS_Y);
        const x1 = @min(x + w, CANVAS_X + CANVAS_W);
        const y1 = @min(y + h, CANVAS_Y + CANVAS_H);
        if (x0 < x1 and y0 < y1) {
            disp.fillRect(x0, y0, x1 - x0, y1 - y0, col);
        }
    }

    fn clipStrokeRect(disp: *eink.EinkDisplay, x: i32, y: i32, w: i32, h: i32, col: u8) void {
        if (w <= 0 or h <= 0) return;
        clipFillRect(disp, x, y, w, 1, col);
        clipFillRect(disp, x, y + h - 1, w, 1, col);
        clipFillRect(disp, x, y, 1, h, col);
        clipFillRect(disp, x + w - 1, y, 1, h, col);
    }

    fn clipText(disp: *eink.EinkDisplay, x: i32, y: i32, s: []const u8, col: u8) void {
        if (y < CANVAS_Y or y + 7 >= CANVAS_Y + CANVAS_H) return;
        if (x < CANVAS_X or x + @as(i32, @intCast(s.len)) * 6 >= CANVAS_X + CANVAS_W) return;
        disp.drawText(x, y, s, col, 1);
    }

    fn paintOverviewHalls(self: *const MapUi, disp: *eink.EinkDisplay, halls: []const RoomBox) void {
        for (halls) |rm| {
            const x0 = self.worldToScreenX(rm.min_x);
            const y0 = self.worldToScreenY(rm.min_z);
            const x1 = self.worldToScreenX(rm.max_x);
            const y1 = self.worldToScreenY(rm.max_z);
            const rw = @max(x1 - x0, 4);
            const rh = @max(y1 - y0, 4);
            clipFillRect(disp, x0, y0, rw, rh, Col.silver);
            clipStrokeRect(disp, x0, y0, rw, rh, Col.teal);
            if (rw >= @as(i32, @intCast(rm.label.len)) * 6 + 4 and rh >= 11) {
                clipText(disp, x0 + 2, y0 + 3, rm.label, Col.teal);
            }
        }
    }

    fn paintRoomList(self: *const MapUi, disp: *eink.EinkDisplay, rooms: []const RoomBox, is_current_map: bool, active_id: u8, visited_mask: u16) void {
        for (rooms) |rm| {
            const bit: u16 = @as(u16, 1) << @intCast(@min(rm.id, 15));
            const active = is_current_map and (rm.id == active_id);
            if (!active and (visited_mask & bit) == 0) continue;

            const x0 = self.worldToScreenX(rm.min_x);
            const y0 = self.worldToScreenY(rm.min_z);
            const x1 = self.worldToScreenX(rm.max_x);
            const y1 = self.worldToScreenY(rm.max_z);
            const rw = @max(x1 - x0, 4);
            const rh = @max(y1 - y0, 4);
            const fill: u8 = if (active) Col.mint_soft else Col.white;
            clipFillRect(disp, x0, y0, rw, rh, fill);
            clipStrokeRect(disp, x0, y0, rw, rh, if (active) Col.teal else Col.black);
            if (active and rw > 6 and rh > 6) {
                clipStrokeRect(disp, x0 + 1, y0 + 1, rw - 2, rh - 2, Col.teal);
            }
            const lbl_w: i32 = @as(i32, @intCast(rm.label.len)) * 6;
            if (rw >= lbl_w + 4 and rh >= 11) {
                clipText(disp, x0 + @divTrunc(rw - lbl_w, 2), y0 + 3, rm.label, if (active) Col.teal else Col.dark);
            }
        }
    }

    fn paintCanvas(self: *const MapUi, disp: *eink.EinkDisplay, snap: *const MapSnapshot) void {
        disp.fillRect(CANVAS_X, CANVAS_Y, CANVAS_W, CANVAS_H, Col.cream);
        disp.ditherRect(CANVAS_X, CANVAS_Y, CANVAS_W, CANVAS_H, Col.cream, Col.white, 1);

        const is_cur = (self.viewed_map == snap.current_map);

        switch (self.viewed_map) {
            .deck_a => {
                // Hallways are permanent station infrastructure, so keep the widened 3m routes
                // visible even before the player has visited every adjoining room.
                self.paintOverviewHalls(disp, &DECK_A_HALLS);
                self.paintRoomList(disp, &DECK_A_ROOMS, is_cur, snap.active_room_id, snap.visited_rooms[@intFromEnum(MapId.deck_a)]);
            },
            .deck_b => {
                self.paintRoomList(disp, &DECK_B_ROOMS, is_cur, snap.active_room_id, snap.visited_rooms[@intFromEnum(MapId.deck_b)]);
            },
            .deck_c => {
                self.paintRoomList(disp, &DECK_C_ROOMS, is_cur, snap.active_room_id, snap.visited_rooms[@intFromEnum(MapId.deck_c)]);
            },
            .tau9 => {
                // Dotted orbital transit corridor from DEEP-89 (0, 0) to Quincy (135, -520)
                var step_k: usize = 1;
                while (step_k < 24) : (step_k += 1) {
                    const u = @as(f32, @floatFromInt(step_k)) / 24.0;
                    const gx = self.worldToScreenX(135.0 * u);
                    const gy = self.worldToScreenY(-520.0 * u);
                    clipFillRect(disp, gx - 1, gy - 1, 2, 2, Col.mid);
                }
                // DEEP-89 Station marker at origin (0, 0)
                const d_x = self.worldToScreenX(0.0);
                const d_y = self.worldToScreenY(0.0);
                clipFillRect(disp, d_x - 8, d_y - 5, 16, 10, Col.silver);
                clipStrokeRect(disp, d_x - 8, d_y - 5, 16, 10, Col.black);
                clipText(disp, d_x + 11, d_y - 3, "DEEP-89", Col.black);

                // Quincy's Trading Post + Eastern Dreadnaught Spaceport wing at (135..855, -520)
                const q_x = self.worldToScreenX(135.0);
                const q_y = self.worldToScreenY(-520.0);
                const sp_x = self.worldToScreenX(135.0 + 520.0);
                clipFillRect(disp, q_x - 10, q_y - 6, @max(sp_x - q_x + 16, 22), 12, Col.cyan_soft);
                clipStrokeRect(disp, q_x - 10, q_y - 6, @max(sp_x - q_x + 16, 22), 12, Col.teal);
                clipText(disp, q_x - 8, q_y - 16, "QUINCY + SPACEPORT", Col.teal);
            },
            .quincy => {
                // 12x5 Quincy city tiles (`tx in -3..8, tz in -2..2`, each 80x80m)
                var ty: i32 = -2;
                while (ty <= 2) : (ty += 1) {
                    var tx: i32 = -3;
                    while (tx <= 8) : (tx += 1) {
                        const cx: f32 = @as(f32, @floatFromInt(tx)) * 80.0;
                        const cz: f32 = @as(f32, @floatFromInt(ty)) * 80.0;
                        const x0 = self.worldToScreenX(cx - 40.0);
                        const y0 = self.worldToScreenY(cz - 40.0);
                        const x1 = self.worldToScreenX(cx + 40.0);
                        const y1 = self.worldToScreenY(cz + 40.0);
                        const tw = @max(x1 - x0, 2);
                        const th = @max(y1 - y0, 2);

                        const bit_idx: u6 = @intCast((ty + 2) * 12 + (tx + 3));
                        const loaded = (snap.quincy_loaded_tiles & (@as(u64, 1) << bit_idx)) != 0;
                        const is_cur_tile = is_cur and (tx == snap.quincy_tile_x and ty == snap.quincy_tile_y);

                        const fill: u8 = if (is_cur_tile)
                            Col.mint_soft
                        else if (tx >= 4)
                            Col.silver
                        else if (loaded)
                            Col.white
                        else
                            Col.cream;
                        clipFillRect(disp, x0, y0, tw, th, fill);
                        clipStrokeRect(disp, x0, y0, tw, th, if (is_cur_tile) Col.teal else Col.silver);
                    }
                }

                // Renn Heavy Spaceport Megawarehouse (x = 280..600, z = -200..200) & 8 Edge Docks (x = 600..718)
                const sp_x0 = self.worldToScreenX(280.0);
                const sp_y0 = self.worldToScreenY(-200.0);
                const sp_x1 = self.worldToScreenX(718.0);
                const sp_y1 = self.worldToScreenY(200.0);
                const sp_w = @max(sp_x1 - sp_x0, 4);
                const sp_h = @max(sp_y1 - sp_y0, 4);
                clipStrokeRect(disp, sp_x0, sp_y0, sp_w, sp_h, Col.black);
                const dock_zs = [4]f32{ -135.0, -45.0, 45.0, 135.0 };
                for (dock_zs) |dz| {
                    const dx0 = self.worldToScreenX(600.0);
                    const dx1 = self.worldToScreenX(765.0);
                    const dy0 = self.worldToScreenY(dz - 18.0);
                    const dy1 = self.worldToScreenY(dz + 18.0);
                    clipFillRect(disp, dx0, dy0, @max(dx1 - dx0, 3), @max(dy1 - dy0, 3), Col.amber);
                    clipStrokeRect(disp, dx0, dy0, @max(dx1 - dx0, 3), @max(dy1 - dy0, 3), Col.black);
                }
                if (sp_w >= 46 and sp_h >= 16) {
                    clipText(disp, sp_x0 + 4, sp_y0 + 4, "SPACEPORT 16x", Col.black);
                }

                // Live walkable streets & interiors when in Quincy
                if (is_cur) {
                    for (snap.live_rects[0..snap.live_rect_count]) |r| {
                        const x0 = self.worldToScreenX(r.min_x);
                        const y0 = self.worldToScreenY(r.min_z);
                        const x1 = self.worldToScreenX(r.max_x);
                        const y1 = self.worldToScreenY(r.max_z);
                        const rw = @max(x1 - x0, 2);
                        const rh = @max(y1 - y0, 2);
                        clipFillRect(disp, x0, y0, rw, rh, Col.silver);
                        clipStrokeRect(disp, x0, y0, rw, rh, Col.mid);
                    }
                }

                // Underground Maglev Subway Lines (EW Express: -168..+320 at z=-25.2; NS Loop: -168..+168 at x=-18.8)
                const sub_ew_x0 = self.worldToScreenX(-168.0);
                const sub_ew_x1 = self.worldToScreenX(320.0);
                const sub_ew_y = self.worldToScreenY(-25.2);
                clipFillRect(disp, sub_ew_x0, sub_ew_y - 1, @max(sub_ew_x1 - sub_ew_x0, 2), 2, Col.cobalt);

                const sub_ns_x = self.worldToScreenX(-18.8);
                const sub_ns_y0 = self.worldToScreenY(-168.0);
                const sub_ns_y1 = self.worldToScreenY(168.0);
                clipFillRect(disp, sub_ns_x - 1, sub_ns_y0, 2, @max(sub_ns_y1 - sub_ns_y0, 2), Col.teal);
                // Major interchanges and the west-side Central Apron subway entrance.
                for ([_][2]f32{
                    .{ -168.0, -25.2 }, .{ 16.0, -25.2 }, .{ 168.0, -25.2 }, .{ 320.0, -25.2 },
                    .{ -18.8, -168.0 }, .{ -18.8, -22.0 }, .{ -18.8, 168.0 },
                    .{ 20.3, -8.0 },
                }) |station| {
                    const mx = self.worldToScreenX(station[0]);
                    const my = self.worldToScreenY(station[1]);
                    clipFillRect(disp, mx - 2, my - 2, 5, 5, Col.cobalt);
                    clipStrokeRect(disp, mx - 2, my - 2, 5, 5, Col.white);
                }

                // Live Maglev Car indicators
                const tr_ew_x = self.worldToScreenX(snap.sub_ew_x);
                clipFillRect(disp, tr_ew_x - 4, sub_ew_y - 3, 8, 6, Col.amber);
                clipStrokeRect(disp, tr_ew_x - 4, sub_ew_y - 3, 8, 6, Col.black);
                const tr_ns_y = self.worldToScreenY(snap.sub_ns_z);
                clipFillRect(disp, sub_ns_x - 3, tr_ns_y - 4, 6, 8, Col.amber);
                clipStrokeRect(disp, sub_ns_x - 3, tr_ns_y - 4, 6, 8, Col.black);
                if (self.px_per_m >= 0.55) {
                    clipText(disp, tr_ew_x + 5, sub_ew_y - 3, "A", Col.ochre);
                    clipText(disp, sub_ns_x + 5, tr_ns_y - 3, "B", Col.cobalt);
                }

                // Central Founder's Apron
                const ax0 = self.worldToScreenX(-26.5);
                const ay0 = self.worldToScreenY(-26.5);
                const ax1 = self.worldToScreenX(26.5);
                const ay1 = self.worldToScreenY(26.5);
                const aw = @max(ax1 - ax0, 4);
                const ah = @max(ay1 - ay0, 4);
                clipFillRect(disp, ax0, ay0, aw, ah, Col.white);
                clipStrokeRect(disp, ax0, ay0, aw, ah, Col.black);
                if (aw >= 34 and ah >= 12) {
                    clipText(disp, ax0 + 3, ay0 + 3, "APRON", Col.dark);
                }

                // Fuel kiosk, Control booth, and Downtown Job Agency markers when zoomed in
                if (self.px_per_m >= 0.85) {
                    const jx = self.worldToScreenX(-7.62);
                    const jy = self.worldToScreenY(30.20);
                    clipFillRect(disp, jx - 3, jy - 3, 6, 6, Col.jade);
                    clipStrokeRect(disp, jx - 3, jy - 3, 6, 6, Col.black);
                    clipText(disp, jx - 32, jy - 3, "JOBS", Col.jade);
                }
                if (self.px_per_m >= 1.2) {
                    const fx = self.worldToScreenX(5.5);
                    const fy = self.worldToScreenY(8.0);
                    clipFillRect(disp, fx - 2, fy - 2, 5, 5, Col.amber);
                    clipText(disp, fx + 4, fy - 3, "FUEL", Col.ochre);

                    const cx = self.worldToScreenX(-5.5);
                    const cy = self.worldToScreenY(6.0);
                    clipFillRect(disp, cx - 2, cy - 2, 5, 5, Col.cobalt);
                    clipText(disp, cx - 28, cy - 3, "CTRL", Col.cobalt);
                }
            },
        }

        if (self.viewed_map == .quincy and is_cur and snap.qtp_route != 0) {
            self.paintQtpRoute(disp, snap);
        }

        if (self.viewed_map == .quincy and snap.job_active) {
            self.paintJobBeacon(disp, snap);
        }

        // Draw Ship (Skiff) marker if it belongs on the currently viewed map
        if (snap.ship_loc.mapId() == self.viewed_map) {
            const sx = self.worldToScreenX(snap.ship_x);
            const sy = self.worldToScreenY(snap.ship_z);
            self.paintShipMarker(disp, sx, sy);
        }

        // Draw Player marker if player is on the currently viewed map
        if (is_cur) {
            const px = self.worldToScreenX(snap.player_x);
            const py = self.worldToScreenY(snap.player_z);
            self.paintPlayerMarker(disp, px, py, snap.player_yaw_deg);
            if (self.viewed_map == .quincy) self.paintSubwayArrivalBoard(disp, snap);
        }
    }

    fn ewTrainLocation(x: f32) []const u8 {
        if (@abs(x - (-168.0)) < 5.0) return "GUILDS";
        if (@abs(x - 16.0) < 5.0) return "APRON";
        if (@abs(x - 168.0) < 5.0) return "REFINERY";
        if (@abs(x - 320.0) < 5.0) return "SPACEPORT";
        if (x < 16.0) return "GUILDS↔APRON";
        if (x < 168.0) return "APRON↔REFINERY";
        return "REFINERY↔SPACEPORT";
    }

    fn nsTrainLocation(z: f32) []const u8 {
        if (@abs(z - (-168.0)) < 5.0) return "CITADEL";
        if (@abs(z - (-22.0)) < 5.0) return "APRON XFER";
        if (@abs(z - 168.0) < 5.0) return "GRAND SOUK";
        if (z < -22.0) return "CITADEL↔APRON";
        return "APRON↔SOUK";
    }

    fn arrivalText(buf: []u8, eta_min: f32) []const u8 {
        if (eta_min <= 0.1) return "NOW";
        return std.fmt.bufPrint(buf, "{d:.0}m", .{@ceil(eta_min)}) catch "--";
    }

    fn paintSubwayArrivalBoard(_: *const MapUi, disp: *eink.EinkDisplay, snap: *const MapSnapshot) void {
        // Live arrivals card on the city map. Amber train markers above show
        // the actual moving positions; the rows give the nearest station ETAs.
        disp.roundRect(4, 180, 352, 40, 3, Col.white, Col.black);
        disp.drawText(10, 183, "QTP METRO • LIVE TRAIN POSITIONS / ETA", Col.cobalt, 1);
        var ew_buf: [12]u8 = undefined;
        var ns_buf: [12]u8 = undefined;
        const ew_eta = arrivalText(&ew_buf, snap.sub_ew_eta_min);
        const ns_eta = arrivalText(&ns_buf, snap.sub_ns_eta_min);
        var ew_line: [58]u8 = undefined;
        var ns_line: [58]u8 = undefined;
        const ew = std.fmt.bufPrint(&ew_line, "A {s} → {s} {s}", .{ ewTrainLocation(snap.sub_ew_x), ewStopName(snap.sub_ew_stop), ew_eta }) catch "A EXPRESS ARRIVAL";
        const ns = std.fmt.bufPrint(&ns_line, "B {s} → {s} {s}", .{ nsTrainLocation(snap.sub_ns_z), nsStopName(snap.sub_ns_stop), ns_eta }) catch "B LOOP ARRIVAL";
        disp.drawText(10, 196, ew, Col.dark, 1);
        disp.drawText(10, 208, ns, Col.dark, 1);
    }

    fn ewStopName(stop: u8) []const u8 {
        return switch (stop) {
            0 => "GUILDS",
            1 => "APRON",
            2 => "REFINERY",
            else => "SPACEPORT",
        };
    }

    fn nsStopName(stop: u8) []const u8 {
        return switch (stop) {
            0 => "CITADEL",
            1 => "APRON XFER",
            else => "SOUK",
        };
    }

    fn qtpRouteTarget(route: u8, snap: *const MapSnapshot) ?struct { x: f32, z: f32, label: []const u8 } {
        const underground = snap.player_underground;
        return switch (route) {
            1 => if (underground)
                .{ .x = 16.0, .z = -25.2, .label = "CENTRAL METRO PLATFORM" }
            else
                .{ .x = 20.3, .z = -8.0, .label = "SUBWAY STAIRWELL" },
            2 => if (underground)
                .{ .x = 320.0, .z = -18.2, .label = "SPACEPORT METRO EXIT" }
            else if (snap.player_x >= 280.0)
                .{ .x = 525.0, .z = -24.2, .label = "DREADNAUGHT BERTH L1-02" }
            else
                .{ .x = 20.3, .z = -8.0, .label = "METRO → SPACEPORT EXPRESS" },
            3 => .{ .x = 5.5, .z = 8.0, .label = "DEUTERIUM FUEL KIOSK" },
            4 => .{ .x = -5.5, .z = 6.0, .label = "QTP STATION CONTROL" },
            5 => .{ .x = -7.62, .z = 30.20, .label = "QUINCY JOB AGENCY" },
            6 => if (snap.job_active)
                .{ .x = snap.job_beacon_x, .z = snap.job_beacon_z, .label = snap.jobLabelSlice() }
            else
                .{ .x = -7.62, .z = 30.20, .label = "QUINCY JOB AGENCY" },
            else => null,
        };
    }

    fn paintJobBeacon(self: *const MapUi, disp: *eink.EinkDisplay, snap: *const MapSnapshot) void {
        const bx = self.worldToScreenX(snap.job_beacon_x);
        const by = self.worldToScreenY(snap.job_beacon_z);
        if (bx < CANVAS_X + 6 or bx >= CANVAS_X + CANVAS_W - 6) return;
        if (by < CANVAS_Y + 22 or by >= CANVAS_Y + CANVAS_H - 42) return;

        // Concentric beacon target + crosshair ticks so the active job pops on the e-ink map.
        disp.circle(bx, by, 8, Col.white, Col.jade);
        disp.circle(bx, by, 4, Col.amber, Col.black);
        clipFillRect(disp, bx - 11, by, 4, 1, Col.jade);
        clipFillRect(disp, bx + 8, by, 4, 1, Col.jade);
        clipFillRect(disp, bx, by - 11, 1, 4, Col.jade);
        clipFillRect(disp, bx, by + 8, 1, 4, Col.jade);

        var tag_buf: [48]u8 = undefined;
        const lbl = snap.jobLabelSlice();
        const tag = if (lbl.len > 0)
            std.fmt.bufPrint(&tag_buf, "JOB: {s} +{d}CR", .{ lbl, snap.job_payout }) catch "JOB BEACON"
        else
            "JOB BEACON";
        const tag_w: i32 = @as(i32, @intCast(tag.len)) * 6 + 6;
        const tx = @min(@max(bx + 10, CANVAS_X + 4), CANVAS_X + CANVAS_W - tag_w - 4);
        const ty = @min(@max(by - 6, CANVAS_Y + 22), CANVAS_Y + CANVAS_H - 54);
        disp.roundRect(tx - 2, ty - 2, tag_w, 12, 2, Col.white, Col.jade);
        disp.drawText(tx + 1, ty, tag, Col.black, 1);
    }

    fn paintQtpRoute(self: *const MapUi, disp: *eink.EinkDisplay, snap: *const MapSnapshot) void {
        const goal = qtpRouteTarget(snap.qtp_route, snap) orelse return;
        const dot_col: u8 = if (snap.qtp_route == 6 and snap.job_active) Col.jade else Col.ochre;
        var i: usize = 0;
        while (i <= 32) : (i += 1) {
            const u = @as(f32, @floatFromInt(i)) / 32.0;
            const wx = snap.player_x + (goal.x - snap.player_x) * u;
            const wz = snap.player_z + (goal.z - snap.player_z) * u;
            const sx = self.worldToScreenX(wx);
            const sy = self.worldToScreenY(wz);
            clipFillRect(disp, sx - 1, sy - 1, 3, 3, dot_col);
        }
        const tx = self.worldToScreenX(goal.x);
        const ty = self.worldToScreenY(goal.z);
        if (!(snap.qtp_route == 6 and snap.job_active)) {
            disp.circle(tx, ty, 5, Col.amber, Col.black);
            if (tx >= CANVAS_X + 2 and tx < CANVAS_X + CANVAS_W - 80 and ty >= CANVAS_Y + 18 and ty < CANVAS_Y + CANVAS_H - 10) {
                clipText(disp, tx + 7, ty - 3, goal.label, Col.ochre);
            }
        }
    }

    fn paintShipMarker(_: *const MapUi, disp: *eink.EinkDisplay, sx: i32, sy: i32) void {
        if (sx < CANVAS_X + 4 or sx >= CANVAS_X + CANVAS_W - 4) return;
        if (sy < CANVAS_Y + 4 or sy >= CANVAS_Y + CANVAS_H - 4) return;
        // Diamond hull icon in amber + black border
        disp.fillRect(sx - 4, sy - 2, 9, 5, Col.amber);
        disp.fillRect(sx - 2, sy - 4, 5, 9, Col.amber);
        disp.strokeRect(sx - 4, sy - 2, 9, 5, Col.black);
        disp.setPixel(sx, sy - 4, Col.black);
        disp.setPixel(sx, sy + 4, Col.black);
        clipText(disp, sx + 7, sy - 3, "SKIFF", Col.ochre);
    }

    fn paintPlayerMarker(_: *const MapUi, disp: *eink.EinkDisplay, px: i32, py: i32, yaw_deg: f32) void {
        if (px < CANVAS_X + 5 or px >= CANVAS_X + CANVAS_W - 5) return;
        if (py < CANVAS_Y + 5 or py >= CANVAS_Y + CANVAS_H - 5) return;
        // Heading vector (yaw=0 -> -Z = up on screen, +yaw -> -X = left)
        const rad = yaw_deg * (std.math.pi / 180.0);
        const dx = -@sin(rad);
        const dy = -@cos(rad);
        const hx: i32 = px + @as(i32, @intFromFloat(@round(dx * 9.0)));
        const hy: i32 = py + @as(i32, @intFromFloat(@round(dy * 9.0)));
        if (hx >= CANVAS_X and hx < CANVAS_X + CANVAS_W and hy >= CANVAS_Y and hy < CANVAS_Y + CANVAS_H) {
            disp.line(px, py, hx, hy, Col.black);
        }
        disp.circle(px, py, 4, Col.teal, Col.black);
        disp.setPixel(px, py, Col.white);
    }

    fn paintFooter(_: *const MapUi, disp: *eink.EinkDisplay, snap: *const MapSnapshot) void {
        disp.fillRect(0, 222, 360, 18, Col.white);
        disp.fillRect(0, 222, 360, 1, Col.black);

        disp.circle(8, 231, 3, Col.teal, Col.black);
        const loc = snap.zoneLabelSlice();
        disp.drawText(15, 227, if (loc.len > 0) loc else snap.current_map.shortLabel(), Col.black, 1);

        disp.fillRect(216, 228, 6, 6, Col.amber);
        disp.strokeRect(216, 228, 6, 6, Col.black);
        disp.drawText(225, 227, "SKIFF:", Col.dark, 1);
        disp.drawText(262, 227, snap.ship_loc.shortLabel(), Col.black, 1);
    }
};

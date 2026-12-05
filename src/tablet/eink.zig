const std = @import("std");
const pf = @import("pixel_font.zig");

/// E-Ink Semi-Full-Color Display Hardware:
/// Resolution: 360x240 (3:2 slate aspect).
/// Each RGB channel has strictly 5 discrete levels: 0%, 25%, 50%, 75%, 100%
/// (1/4 of the spectrum between adjacent levels -> 5 * 5 * 5 = 125 total colors).
pub const WIDTH: usize = 360;
pub const HEIGHT: usize = 240;
pub const NUM_PIXELS: usize = WIDTH * HEIGHT;

pub const LEVELS_PER_CHANNEL: u8 = 5;
pub const PALETTE_SIZE: u8 = 125;
pub const TRANSPARENT: u8 = 255;

/// Exact 5-level hardware output bytes: 0%, 25%, 50%, 75%, 100%.
pub const LEVEL_TO_U8 = [5]u8{ 0, 64, 128, 191, 255 };
pub const LEVEL_TO_F32 = [5]f32{ 0.0, 0.25, 0.50, 0.75, 1.0 };

pub inline fn rgb5(r: u8, g: u8, b: u8) u8 {
    const rc: u8 = @min(r, 4);
    const gc: u8 = @min(g, 4);
    const bc: u8 = @min(b, 4);
    return rc * 25 + gc * 5 + bc;
}

pub inline fn sanitizeColor(c: u8) u8 {
    return if (c >= PALETTE_SIZE) (c % PALETTE_SIZE) else c;
}

pub inline fn unpackLevels(c: u8) struct { r: u8, g: u8, b: u8 } {
    const idx = sanitizeColor(c);
    return .{
        .r = idx / 25,
        .g = (idx / 5) % 5,
        .b = idx % 5,
    };
}

pub inline fn isAllowedChannelByte(b: u8) bool {
    return b == 0 or b == 64 or b == 128 or b == 191 or b == 255;
}

/// Standard named colors in the 5x5x5 palette (mostly B&W e-ink + 5-level color accents).
pub const Col = struct {
    pub const black: u8 = rgb5(0, 0, 0); // 0%
    pub const dark: u8 = rgb5(1, 1, 1); // 25%
    pub const mid: u8 = rgb5(2, 2, 2); // 50%
    pub const silver: u8 = rgb5(3, 3, 3); // 75%
    pub const white: u8 = rgb5(4, 4, 4); // 100%

    // Warm e-ink paper & wood accents
    pub const cream: u8 = rgb5(4, 4, 3);
    pub const wood_light: u8 = rgb5(3, 2, 1);
    pub const wood_dark: u8 = rgb5(2, 1, 0);
    pub const amber: u8 = rgb5(4, 2, 0);
    pub const ochre: u8 = rgb5(3, 2, 0);
    pub const rust: u8 = rgb5(3, 1, 0);
    pub const teal: u8 = rgb5(0, 2, 3);
    pub const cyan_soft: u8 = rgb5(2, 3, 4);
    pub const jade: u8 = rgb5(1, 3, 1);
    pub const mint_soft: u8 = rgb5(3, 4, 3);
    pub const plum: u8 = rgb5(2, 1, 3);
    pub const cobalt: u8 = rgb5(0, 1, 3);
};

pub const EinkDisplay = struct {
    vram: [NUM_PIXELS]u8 = @splat(Col.white),
    rgba: [NUM_PIXELS * 4]u8 = @splat(255),
    flash_timer: f32 = 0.0,
    flash_duration: f32 = 0.18,

    pub fn triggerRefresh(self: *EinkDisplay, full: bool) void {
        self.flash_duration = if (full) 0.18 else 0.08;
        self.flash_timer = self.flash_duration;
    }

    pub fn step(self: *EinkDisplay, dt: f32) void {
        if (self.flash_timer > 0.0) {
            self.flash_timer = @max(0.0, self.flash_timer - dt);
        }
    }

    pub fn clear(self: *EinkDisplay, col: u8) void {
        @memset(&self.vram, sanitizeColor(col));
    }

    pub inline fn setPixel(self: *EinkDisplay, x: i32, y: i32, col: u8) void {
        if (col == TRANSPARENT) return;
        if (x < 0 or y < 0 or x >= @as(i32, WIDTH) or y >= @as(i32, HEIGHT)) return;
        const ux: usize = @intCast(x);
        const uy: usize = @intCast(y);
        self.vram[uy * WIDTH + ux] = sanitizeColor(col);
    }

    pub fn fillRect(self: *EinkDisplay, x: i32, y: i32, w: i32, h: i32, col: u8) void {
        if (col == TRANSPARENT or w <= 0 or h <= 0) return;
        const sc = sanitizeColor(col);
        const x0: usize = @intCast(@max(x, 0));
        const y0: usize = @intCast(@max(y, 0));
        const x1: usize = @intCast(@min(x + w, @as(i32, WIDTH)));
        const y1: usize = @intCast(@min(y + h, @as(i32, HEIGHT)));
        if (x0 >= x1 or y0 >= y1) return;
        for (y0..y1) |py| {
            @memset(self.vram[py * WIDTH + x0 .. py * WIDTH + x1], sc);
        }
    }

    pub fn ditherRect(self: *EinkDisplay, x: i32, y: i32, w: i32, h: i32, col_a: u8, col_b: u8, pat: u8) void {
        if (w <= 0 or h <= 0) return;
        const ca = sanitizeColor(col_a);
        const cb = sanitizeColor(col_b);
        const x0: usize = @intCast(@max(x, 0));
        const y0: usize = @intCast(@max(y, 0));
        const x1: usize = @intCast(@min(x + w, @as(i32, WIDTH)));
        const y1: usize = @intCast(@min(y + h, @as(i32, HEIGHT)));
        if (x0 >= x1 or y0 >= y1) return;
        for (y0..y1) |py| {
            for (x0..x1) |px| {
                const use_b = switch (pat) {
                    1 => ((px & 1) == 0 and (py & 1) == 0),
                    2 => ((py & 1) == 0),
                    3 => (((px + py * 2) % 4) == 0),
                    else => (((px + py) & 1) == 1),
                };
                self.vram[py * WIDTH + px] = if (use_b) cb else ca;
            }
        }
    }

    pub fn strokeRect(self: *EinkDisplay, x: i32, y: i32, w: i32, h: i32, col: u8) void {
        if (col == TRANSPARENT or w <= 0 or h <= 0) return;
        self.fillRect(x, y, w, 1, col);
        self.fillRect(x, y + h - 1, w, 1, col);
        self.fillRect(x, y, 1, h, col);
        self.fillRect(x + w - 1, y, 1, h, col);
    }

    pub fn roundRect(self: *EinkDisplay, x: i32, y: i32, w: i32, h: i32, radius: i32, fill_col: u8, border_col: u8) void {
        if (w <= 0 or h <= 0) return;
        const r = std.math.clamp(radius, 0, @divTrunc(@min(w, h), 2));
        const r_sq = r * r;

        var py: i32 = 0;
        while (py < h) : (py += 1) {
            var px: i32 = 0;
            while (px < w) : (px += 1) {
                var dx: i32 = 0;
                var dy: i32 = 0;
                if (px < r) dx = r - 1 - px else if (px >= w - r) dx = px - (w - r);
                if (py < r) dy = r - 1 - py else if (py >= h - r) dy = py - (h - r);

                const d2 = dx * dx + dy * dy;
                if (r > 0 and d2 > r_sq) continue;

                var is_border = (px == 0 or py == 0 or px == w - 1 or py == h - 1);
                if (!is_border and r > 0 and (dx > 0 or dy > 0)) {
                    const inner_r = @max(r - 1, 0);
                    if (d2 >= inner_r * inner_r) is_border = true;
                }

                if (is_border and border_col != TRANSPARENT) {
                    self.setPixel(x + px, y + py, border_col);
                } else if (fill_col != TRANSPARENT) {
                    self.setPixel(x + px, y + py, fill_col);
                }
            }
        }
    }

    pub fn circle(self: *EinkDisplay, cx: i32, cy: i32, r: i32, fill_col: u8, border_col: u8) void {
        if (r <= 0) return;
        const r_out2 = r * r + r;
        const r_in = @max(r - 1, 0);
        const r_in2 = r_in * r_in;

        var dy: i32 = -r;
        while (dy <= r) : (dy += 1) {
            var dx: i32 = -r;
            while (dx <= r) : (dx += 1) {
                const d2 = dx * dx + dy * dy;
                if (d2 > r_out2) continue;
                if (d2 >= r_in2 and border_col != TRANSPARENT) {
                    self.setPixel(cx + dx, cy + dy, border_col);
                } else if (fill_col != TRANSPARENT) {
                    self.setPixel(cx + dx, cy + dy, fill_col);
                }
            }
        }
    }

    pub fn line(self: *EinkDisplay, x0_in: i32, y0_in: i32, x1_in: i32, y1_in: i32, col: u8) void {
        if (col == TRANSPARENT) return;
        var x0 = x0_in;
        var y0 = y0_in;
        const x1 = x1_in;
        const y1 = y1_in;
        const dx: i32 = @intCast(@abs(x1 - x0));
        const sx: i32 = if (x0 < x1) 1 else -1;
        const dy: i32 = -@as(i32, @intCast(@abs(y1 - y0)));
        const sy: i32 = if (y0 < y1) 1 else -1;
        var err = dx + dy;

        var guard: usize = 0;
        while (guard < 1024) : (guard += 1) {
            self.setPixel(x0, y0, col);
            if (x0 == x1 and y0 == y1) break;
            const e2 = 2 * err;
            if (e2 >= dy) {
                err += dy;
                x0 += sx;
            }
            if (e2 <= dx) {
                err += dx;
                y0 += sy;
            }
        }
    }

    pub fn drawChar(self: *EinkDisplay, x: i32, y: i32, ch: u8, col: u8, scale_in: i32) void {
        if (col == TRANSPARENT) return;
        const s = std.math.clamp(scale_in, 1, 4);
        const idx: usize = if (ch >= 0x20 and ch <= 0x7E) (ch - 0x20) else ('?' - 0x20);
        const rows = pf.FONT_5X7[idx];

        for (0..7) |ry| {
            const bits = rows[ry];
            if (bits == 0) continue;
            for (0..5) |rx| {
                const mask: u8 = @as(u8, 0x10) >> @intCast(rx);
                if ((bits & mask) != 0) {
                    const px = x + @as(i32, @intCast(rx)) * s;
                    const py = y + @as(i32, @intCast(ry)) * s;
                    if (s == 1) {
                        self.setPixel(px, py, col);
                    } else {
                        self.fillRect(px, py, s, s, col);
                    }
                }
            }
        }
    }

    pub fn drawText(self: *EinkDisplay, x: i32, y: i32, str: []const u8, col: u8, scale_in: i32) void {
        const s = std.math.clamp(scale_in, 1, 4);
        var cx = x;
        for (str) |ch| {
            if (ch == 0) break;
            if (ch == '\n') {
                cx = x;
                continue;
            }
            self.drawChar(cx, y, ch, col, s);
            cx += pf.CELL_W * s;
        }
    }

    pub fn drawInt(self: *EinkDisplay, x: i32, y: i32, val: i32, col: u8, scale_in: i32) void {
        var buf: [24]u8 = undefined;
        const s = std.fmt.bufPrint(&buf, "{d}", .{val}) catch return;
        self.drawText(x, y, s, col, scale_in);
    }

    pub fn drawTextWrapped(
        self: *EinkDisplay,
        x: i32,
        y: i32,
        max_cols: i32,
        max_rows: i32,
        line_h: i32,
        str: []const u8,
        col: u8,
        show_cursor: bool,
        cursor_col: u8,
    ) void {
        if (max_cols <= 0 or max_rows <= 0) return;
        var col_idx: i32 = 0;
        var row_idx: i32 = 0;
        const lh = @max(line_h, 8);

        for (str) |ch| {
            if (ch == 0) break;
            if (ch == '\n') {
                col_idx = 0;
                row_idx += 1;
                if (row_idx >= max_rows) break;
                continue;
            }
            if (col_idx >= max_cols) {
                col_idx = 0;
                row_idx += 1;
                if (row_idx >= max_rows) break;
            }
            self.drawChar(x + col_idx * pf.CELL_W, y + row_idx * lh, ch, col, 1);
            col_idx += 1;
        }

        if (show_cursor and row_idx < max_rows) {
            if (col_idx >= max_cols) {
                col_idx = 0;
                row_idx += 1;
            }
            if (row_idx < max_rows) {
                self.fillRect(x + col_idx * pf.CELL_W, y + row_idx * lh - 1, 5, 8, cursor_col);
            }
        }
    }

    /// Draws the crisp 11x16 AeriesOS pointer arrow onto VRAM (hotspot at top-left tip 0,0).
    pub fn drawCursor(self: *EinkDisplay, x: i32, y: i32, down: bool) void {
        const CURSOR_W: usize = 11;
        const CURSOR_H: usize = 16;
        // 0 = transparent, 1 = ink black border, 2 = fill, 3 = subtle inner bevel
        const CURSOR_BITMAP = [CURSOR_H][CURSOR_W]u8{
            .{ 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 },
            .{ 1, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0 },
            .{ 1, 2, 1, 0, 0, 0, 0, 0, 0, 0, 0 },
            .{ 1, 2, 2, 1, 0, 0, 0, 0, 0, 0, 0 },
            .{ 1, 2, 2, 2, 1, 0, 0, 0, 0, 0, 0 },
            .{ 1, 2, 2, 2, 2, 1, 0, 0, 0, 0, 0 },
            .{ 1, 2, 2, 2, 2, 2, 1, 0, 0, 0, 0 },
            .{ 1, 2, 2, 2, 2, 2, 2, 1, 0, 0, 0 },
            .{ 1, 2, 2, 2, 2, 2, 2, 2, 1, 0, 0 },
            .{ 1, 2, 2, 2, 2, 2, 3, 3, 3, 1, 0 },
            .{ 1, 2, 2, 2, 2, 2, 1, 1, 1, 1, 1 },
            .{ 1, 2, 2, 1, 2, 2, 1, 0, 0, 0, 0 },
            .{ 1, 2, 1, 0, 1, 2, 3, 1, 0, 0, 0 },
            .{ 1, 1, 0, 0, 1, 2, 3, 1, 0, 0, 0 },
            .{ 1, 0, 0, 0, 0, 1, 2, 3, 1, 0, 0 },
            .{ 0, 0, 0, 0, 0, 0, 1, 1, 0, 0, 0 },
        };

        const fill_col: u8 = if (down) Col.amber else Col.white;
        const bevel_col: u8 = if (down) Col.ochre else Col.silver;

        for (0..CURSOR_H) |ry| {
            const py = y + @as(i32, @intCast(ry));
            if (py < 0 or py >= @as(i32, HEIGHT)) continue;
            for (0..CURSOR_W) |rx| {
                const code = CURSOR_BITMAP[ry][rx];
                if (code == 0) continue;
                const px = x + @as(i32, @intCast(rx));
                if (px < 0 or px >= @as(i32, WIDTH)) continue;
                const col: u8 = switch (code) {
                    1 => Col.black,
                    2 => fill_col,
                    else => bevel_col,
                };
                self.setPixel(px, py, col);
            }
        }
    }

    /// Renders the powered-off residual e-ink sleep screen directly into VRAM.
    pub fn renderPoweredOffPlate(self: *EinkDisplay) void {
        self.ditherRect(0, 0, @intCast(WIDTH), @intCast(HEIGHT), Col.silver, Col.white, 1);
        self.roundRect(58, 66, 244, 108, 6, Col.white, Col.black);
        self.roundRect(62, 70, 236, 18, 3, Col.black, Col.black);
        self.drawText(90, 75, "AERIES SLATE // STANDBY", Col.white, 1);
        self.drawText(86, 100, "AeriesOS Light Edition", Col.black, 1);
        self.drawText(114, 116, "VM POWERED OFF", Col.dark, 1);
        // 5-level e-ink passive pigment swatch
        const sw = [5]u8{ Col.black, Col.dark, Col.mid, Col.wood_light, Col.teal };
        for (sw, 0..) |c, i| {
            self.fillRect(130 + @as(i32, @intCast(i)) * 20, 134, 16, 6, c);
            self.strokeRect(130 + @as(i32, @intCast(i)) * 20, 134, 16, 6, Col.black);
        }
        self.drawText(84, 152, "PRESS [PWR] HARDWARE KEY", Col.mid, 1);
    }

    /// Converts the 5-level indexed VRAM into RGBA8 pixels using ONLY {0, 64, 128, 191, 255}.
    pub fn presentToRgba(self: *EinkDisplay) []const u8 {
        const flash_phase: u8 = if (self.flash_timer <= 0.0)
            0
        else if (self.flash_timer > self.flash_duration * 0.55)
            1 // E-ink inverse pigment clear
        else
            2; // E-ink white paper settle

        for (0..NUM_PIXELS) |i| {
            const lv = unpackLevels(self.vram[i]);
            var r = lv.r;
            var g = lv.g;
            var b = lv.b;
            if (flash_phase == 1) {
                r = 4 - r;
                g = 4 - g;
                b = 4 - b;
            } else if (flash_phase == 2) {
                r = @min(r + 1, 4);
                g = @min(g + 1, 4);
                b = @min(b + 1, 4);
            }
            const base = i * 4;
            self.rgba[base + 0] = LEVEL_TO_U8[r];
            self.rgba[base + 1] = LEVEL_TO_U8[g];
            self.rgba[base + 2] = LEVEL_TO_U8[b];
            self.rgba[base + 3] = 255;
        }
        return &self.rgba;
    }
};

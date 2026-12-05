const std = @import("std");

pub const Glyph = extern struct {
    codepoint: u32,
    u0: f32,
    v0: f32,
    u1: f32,
    v1: f32,
    width: f32,
    height: f32,
    bearing_x: f32,
    bearing_y: f32,
    advance: f32,
};

pub const RawAtlas = extern struct {
    width: c_int = 0,
    height: c_int = 0,
    pixel_height: f32 = 40,
    sdf_spread: f32 = 8,
    ascender: f32 = 32,
    descender: f32 = -8,
    line_height: f32 = 48,
    pixels: ?[*]u8 = null,
    glyphs: ?[*]Glyph = null,
    num_glyphs: c_int = 0,
    family_name: [128]u8 = @splat(0),
};

pub extern fn df_font_build_sdf_atlas(family_hint: [*:0]const u8, pixel_height: c_int, atlas_size: c_int, out: *RawAtlas) bool;
pub extern fn df_font_free_atlas(atlas: *RawAtlas) void;

pub const FontAtlas = struct {
    raw: RawAtlas = .{},
    ascii_lut: [128]?u16 = @splat(null),

    pub fn build(family_hint: [*:0]const u8, pixel_height: c_int, atlas_size: c_int) ?FontAtlas {
        var self = FontAtlas{};
        if (!df_font_build_sdf_atlas(family_hint, pixel_height, atlas_size, &self.raw)) {
            return null;
        }
        const n: usize = @intCast(self.raw.num_glyphs);
        if (self.raw.glyphs) |gs| {
            for (0..n) |i| {
                const cp = gs[i].codepoint;
                if (cp < 128) {
                    self.ascii_lut[cp] = @intCast(i);
                }
            }
        }
        return self;
    }

    pub fn deinit(self: *FontAtlas) void {
        df_font_free_atlas(&self.raw);
        self.ascii_lut = @splat(null);
    }

    pub fn getGlyph(self: *const FontAtlas, cp: u32) ?*const Glyph {
        const gs = self.raw.glyphs orelse return null;
        if (cp < 128) {
            if (self.ascii_lut[cp]) |idx| return &gs[idx];
            return null;
        }
        const n: usize = @intCast(self.raw.num_glyphs);
        for (0..n) |i| {
            if (gs[i].codepoint == cp) return &gs[i];
        }
        if (self.ascii_lut['?']) |idx| return &gs[idx];
        return null;
    }

    pub fn scaleForSize(self: *const FontAtlas, font_px: f32) f32 {
        return font_px / @max(self.raw.pixel_height, 1.0);
    }

    pub fn lineHeight(self: *const FontAtlas, font_px: f32) f32 {
        return self.raw.line_height * self.scaleForSize(font_px);
    }

    pub fn measureWidth(self: *const FontAtlas, text: []const u8, font_px: f32) f32 {
        const s = self.scaleForSize(font_px);
        var w: f32 = 0;
        var it = std.unicode.Utf8View.initUnchecked(text).iterator();
        while (it.nextCodepoint()) |cp| {
            if (self.getGlyph(cp)) |g| {
                w += g.advance * s;
            } else {
                w += font_px * 0.5;
            }
        }
        return w;
    }
};

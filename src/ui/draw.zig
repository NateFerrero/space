const std = @import("std");
const Allocator = std.mem.Allocator;
const m = @import("../math.zig");
const FontAtlas = @import("font.zig").FontAtlas;

pub const Rect = struct {
    x: f32 = 0,
    y: f32 = 0,
    w: f32 = 0,
    h: f32 = 0,

    pub fn contains(self: Rect, px: f32, py: f32) bool {
        return px >= self.x and py >= self.y and px <= self.x + self.w and py <= self.y + self.h;
    }

    pub fn inset(self: Rect, d: f32) Rect {
        return .{
            .x = self.x + d,
            .y = self.y + d,
            .w = @max(self.w - d * 2.0, 0),
            .h = @max(self.h - d * 2.0, 0),
        };
    }
};

pub const UiPrim = extern struct {
    rect: m.Vec4,
    color: m.Vec4,
    border: m.Vec4,
    params: m.Vec4,
    uv: m.Vec4,
    clip: m.Vec4,

    comptime {
        std.debug.assert(@sizeOf(UiPrim) == 96);
    }
};

pub const DrawList = struct {
    gpa: Allocator,
    prims: std.ArrayList(UiPrim) = .empty,
    clip_stack: [16]m.Vec4 = @splat(m.Vec4.init(0, 0, 0, 0)),
    clip_depth: usize = 0,

    pub fn init(gpa: Allocator) DrawList {
        return .{ .gpa = gpa };
    }

    pub fn deinit(self: *DrawList) void {
        self.prims.deinit(self.gpa);
    }

    pub fn clear(self: *DrawList) void {
        self.prims.clearRetainingCapacity();
        self.clip_depth = 0;
    }

    fn currentClip(self: *const DrawList) m.Vec4 {
        if (self.clip_depth == 0) return m.Vec4.init(0, 0, 0, 0);
        return self.clip_stack[self.clip_depth - 1];
    }

    pub fn pushClip(self: *DrawList, r: Rect) void {
        if (self.clip_depth >= self.clip_stack.len) return;
        var next = m.Vec4.init(r.x, r.y, r.x + r.w, r.y + r.h);
        if (self.clip_depth > 0) {
            const prev = self.clip_stack[self.clip_depth - 1];
            next.x = @max(next.x, prev.x);
            next.y = @max(next.y, prev.y);
            next.z = @min(next.z, prev.z);
            next.w = @min(next.w, prev.w);
        }
        self.clip_stack[self.clip_depth] = next;
        self.clip_depth += 1;
    }

    pub fn popClip(self: *DrawList) void {
        if (self.clip_depth > 0) self.clip_depth -= 1;
    }

    pub fn roundedRect(
        self: *DrawList,
        r: Rect,
        color: m.Vec4,
        radius: f32,
        border_col: m.Vec4,
        border_w: f32,
        shadow_blur: f32,
    ) void {
        self.prims.append(self.gpa, .{
            .rect = m.Vec4.init(r.x, r.y, r.w, r.h),
            .color = color,
            .border = m.Vec4.init(border_col.x, border_col.y, border_col.z, border_w),
            .params = m.Vec4.init(0, radius, shadow_blur, border_col.w),
            .uv = m.Vec4{},
            .clip = self.currentClip(),
        }) catch {};
    }

    pub fn circle(self: *DrawList, cx: f32, cy: f32, radius: f32, color: m.Vec4, border_col: m.Vec4, border_w: f32) void {
        self.prims.append(self.gpa, .{
            .rect = m.Vec4.init(cx - radius, cy - radius, radius * 2.0, radius * 2.0),
            .color = color,
            .border = m.Vec4.init(border_col.x, border_col.y, border_col.z, border_w),
            .params = m.Vec4.init(2, radius, 0, border_col.w),
            .uv = m.Vec4{},
            .clip = self.currentClip(),
        }) catch {};
    }

    pub fn attentionPoint(
        self: *DrawList,
        cx: f32,
        cy: f32,
        core_radius: f32,
        glow_radius: f32,
        glow_col: m.Vec4,
        core_col: m.Vec4,
        hover: f32,
        press: f32,
    ) void {
        const r = @max(glow_radius, core_radius * 2.5);
        self.prims.append(self.gpa, .{
            .rect = m.Vec4.init(cx - r, cy - r, r * 2.0, r * 2.0),
            .color = glow_col,
            .border = m.Vec4.init(core_col.x, core_col.y, core_col.z, hover),
            .params = m.Vec4.init(4, core_radius, r, press),
            .uv = m.Vec4{},
            .clip = self.currentClip(),
        }) catch {};
    }

    pub fn imageRect(self: *DrawList, r: Rect, radius: f32, tint: m.Vec4) void {
        self.prims.append(self.gpa, .{
            .rect = m.Vec4.init(r.x, r.y, r.w, r.h),
            .color = tint,
            .border = m.Vec4{},
            .params = m.Vec4.init(3, radius, 0, 0),
            .uv = m.Vec4.init(0, 0, 1, 1),
            .clip = self.currentClip(),
        }) catch {};
    }

    pub fn line(self: *DrawList, ax: f32, ay: f32, bx: f32, by: f32, thickness: f32, color: m.Vec4) void {
        const pad = thickness + 2.0;
        const x0 = @min(ax, bx) - pad;
        const y0 = @min(ay, by) - pad;
        const x1 = @max(ax, bx) + pad;
        const y1 = @max(ay, by) + pad;
        self.prims.append(self.gpa, .{
            .rect = m.Vec4.init(x0, y0, x1 - x0, y1 - y0),
            .color = color,
            .border = m.Vec4{},
            .params = m.Vec4.init(5, thickness, 0, 0),
            .uv = m.Vec4.init(ax, ay, bx, by),
            .clip = self.currentClip(),
        }) catch {};
    }

    pub fn text(self: *DrawList, atlas: *const FontAtlas, x: f32, y_top: f32, font_px: f32, str: []const u8, color: m.Vec4) void {
        const s = atlas.scaleForSize(font_px);
        const baseline = y_top + atlas.raw.ascender * s;
        var pen_x = x;
        const clip = self.currentClip();

        var it = std.unicode.Utf8View.initUnchecked(str).iterator();
        while (it.nextCodepoint()) |cp| {
            if (atlas.getGlyph(cp)) |g| {
                if (g.width > 0 and g.height > 0) {
                    const gx = pen_x + g.bearing_x * s;
                    const gy = baseline - g.bearing_y * s;
                    const gw = g.width * s;
                    const gh = g.height * s;
                    self.prims.append(self.gpa, .{
                        .rect = m.Vec4.init(gx, gy, gw, gh),
                        .color = color,
                        .border = m.Vec4{},
                        .params = m.Vec4.init(1, 0, 0, 0),
                        .uv = m.Vec4.init(g.u0, g.v0, g.u1, g.v1),
                        .clip = clip,
                    }) catch {};
                }
                pen_x += g.advance * s;
            } else {
                pen_x += font_px * 0.5;
            }
        }
    }

    pub fn textInRect(
        self: *DrawList,
        atlas: *const FontAtlas,
        r: Rect,
        font_px: f32,
        str: []const u8,
        color: m.Vec4,
        align_x: enum { left, center, right },
    ) void {
        const w = atlas.measureWidth(str, font_px);
        const s = atlas.scaleForSize(font_px);
        const cap_h = (atlas.raw.ascender - atlas.raw.descender) * s;
        const y_top = r.y + (r.h - cap_h) * 0.5;
        const x = switch (align_x) {
            .left => r.x,
            .center => r.x + (r.w - w) * 0.5,
            .right => r.x + r.w - w,
        };
        self.text(atlas, x, y_top, font_px, str, color);
    }
};

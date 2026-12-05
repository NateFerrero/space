const std = @import("std");
const Allocator = std.mem.Allocator;
const m = @import("../math.zig");
const Theme = @import("theme.zig").Theme;
const draw = @import("draw.zig");
const Rect = draw.Rect;
const DrawList = draw.DrawList;
const FontAtlas = @import("font.zig").FontAtlas;

pub const WidgetId = u64;

pub fn hashId(label: []const u8) WidgetId {
    return std.hash.Wyhash.hash(0x9e3779b97f4a7c15, label);
}

pub fn hashIdIndex(label: []const u8, idx: usize) WidgetId {
    var h = std.hash.Wyhash.init(0x9e3779b97f4a7c15);
    h.update(label);
    h.update(std.mem.asBytes(&idx));
    return h.final();
}

pub const InputState = struct {
    mouse_x: f32 = -1000,
    mouse_y: f32 = -1000,
    mouse_down: bool = false,
    mouse_pressed: bool = false,
    mouse_released: bool = false,
    scroll_y: f32 = 0,

    pub fn endFrame(self: *InputState) void {
        self.mouse_pressed = false;
        self.mouse_released = false;
        self.scroll_y = 0;
    }
};

pub const UiCtx = struct {
    gpa: Allocator,
    dl: DrawList,
    theme: Theme = .{},
    input: InputState = .{},
    viewport_w: f32 = 1360,
    viewport_h: f32 = 840,
    hot_id: WidgetId = 0,
    active_id: WidgetId = 0,
    wants_mouse: bool = false,

    pub fn init(gpa: Allocator) UiCtx {
        return .{
            .gpa = gpa,
            .dl = DrawList.init(gpa),
        };
    }

    pub fn deinit(self: *UiCtx) void {
        self.dl.deinit();
    }

    pub fn beginFrame(self: *UiCtx, vw: f32, vh: f32) void {
        self.viewport_w = vw;
        self.viewport_h = vh;
        self.dl.clear();
        self.hot_id = 0;
        self.wants_mouse = (self.active_id != 0);
    }

    pub fn endFrame(self: *UiCtx) void {
        if (self.input.mouse_released) {
            self.active_id = 0;
        }
        self.input.endFrame();
    }

    pub fn registerSurface(self: *UiCtx, r: Rect) void {
        if (r.contains(self.input.mouse_x, self.input.mouse_y)) {
            self.wants_mouse = true;
        }
    }

    pub fn button(self: *UiCtx, atlas: *const FontAtlas, id_str: []const u8, r: Rect, label: []const u8, active: bool) bool {
        const id = hashId(id_str);
        const hovered = r.contains(self.input.mouse_x, self.input.mouse_y);
        if (hovered) {
            self.wants_mouse = true;
            self.hot_id = id;
            if (self.input.mouse_pressed) {
                self.active_id = id;
            }
        }
        const clicked = (self.active_id == id and self.input.mouse_released and hovered);
        const bg = if (active)
            (if (hovered) self.theme.accent_hover else self.theme.accent)
        else
            (if (hovered) self.theme.control_hover else self.theme.control_bg);
        const fg = if (active) self.theme.accent_fg else self.theme.text;
        self.dl.roundedRect(r, bg, self.theme.px(8), self.theme.border, 1.0, 0);
        self.dl.textInRect(atlas, r, self.theme.px(11.5), label, fg, .center);
        return clicked;
    }

    pub fn panel(self: *UiCtx, r: Rect, radius: f32, hud_style: bool) void {
        self.registerSurface(r);
        const bg = if (hud_style) self.theme.surface_hud else self.theme.surface;
        self.dl.roundedRect(r, bg, radius, self.theme.border, 1.0, if (hud_style) 10.0 else 18.0);
    }
};

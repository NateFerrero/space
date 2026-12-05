const m = @import("../math.zig");
const host = @import("../platform/host.zig");

pub const Theme = struct {
    is_dark: bool = true,
    scale: f32 = 1.0,
    accent: m.Vec4 = m.Vec4.init(0.92, 0.62, 0.24, 1.0), // Retro amber default
    accent_hover: m.Vec4 = m.Vec4.init(0.98, 0.70, 0.34, 1.0),
    accent_fg: m.Vec4 = m.Vec4.init(0.10, 0.08, 0.06, 1.0),

    surface: m.Vec4 = m.Vec4.init(0.12, 0.125, 0.14, 0.94),
    surface_hud: m.Vec4 = m.Vec4.init(0.09, 0.10, 0.12, 0.84),
    card: m.Vec4 = m.Vec4.init(0.17, 0.18, 0.20, 0.96),
    card_hover: m.Vec4 = m.Vec4.init(0.22, 0.23, 0.26, 0.98),
    control_bg: m.Vec4 = m.Vec4.init(0.21, 0.22, 0.25, 1.0),
    control_hover: m.Vec4 = m.Vec4.init(0.27, 0.28, 0.32, 1.0),
    border: m.Vec4 = m.Vec4.init(1.0, 0.94, 0.84, 0.12),
    divider: m.Vec4 = m.Vec4.init(1.0, 1.0, 1.0, 0.08),

    text: m.Vec4 = m.Vec4.init(0.95, 0.94, 0.91, 1.0),
    text_muted: m.Vec4 = m.Vec4.init(0.68, 0.68, 0.66, 1.0),
    danger: m.Vec4 = m.Vec4.init(0.88, 0.28, 0.24, 1.0),
    danger_bg: m.Vec4 = m.Vec4.init(0.22, 0.08, 0.08, 0.95),

    pub fn fromHostStyle(st: host.HostStyle, user_ui_scale: f32) Theme {
        var t = Theme{};
        t.is_dark = st.is_dark;
        t.scale = m.clamp(st.text_scale * user_ui_scale, 0.75, 2.2);
        return t;
    }

    pub fn px(self: *const Theme, v: f32) f32 {
        return v * self.scale;
    }
};

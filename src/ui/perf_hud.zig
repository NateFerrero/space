const std = @import("std");
const m = @import("../math.zig");
const FontAtlas = @import("font.zig").FontAtlas;
const UiCtx = @import("core.zig").UiCtx;
const Rect = @import("draw.zig").Rect;

pub const PerfHistory = struct {
    frame_ms: [120]f32 = @splat(16.6),
    gpu_ms: [120]f32 = @splat(0.25),
    cursor: usize = 0,
    filled: usize = 0,

    pub fn push(self: *PerfHistory, f_ms: f32, g_ms: f32) void {
        self.frame_ms[self.cursor] = m.clamp(f_ms, 0.05, 100.0);
        self.gpu_ms[self.cursor] = m.clamp(g_ms, 0.0, 100.0);
        self.cursor = (self.cursor + 1) % self.frame_ms.len;
        if (self.filled < self.frame_ms.len) self.filled += 1;
    }

    pub fn avgFrameMs(self: *const PerfHistory) f32 {
        if (self.filled == 0) return 16.6;
        var sum: f32 = 0;
        for (0..self.filled) |i| sum += self.frame_ms[i];
        return sum / @as(f32, @floatFromInt(self.filled));
    }

    pub fn avgGpuMs(self: *const PerfHistory) f32 {
        if (self.filled == 0) return 0;
        var sum: f32 = 0;
        for (0..self.filled) |i| sum += self.gpu_ms[i];
        return sum / @as(f32, @floatFromInt(self.filled));
    }
};

pub fn drawPerfHud(
    ui: *UiCtx,
    atlas: *const FontAtlas,
    hist: *const PerfHistory,
    fb_w: i32,
    fb_h: i32,
    msaa_samples: i32,
    tri_count: usize,
    quad_count: usize,
    margin: f32,
) void {
    const w = ui.theme.px(284);
    const h = ui.theme.px(148);
    const r = Rect{
        .x = @max(ui.viewport_w - margin - w, margin),
        .y = margin,
        .w = w,
        .h = h,
    };
    ui.panel(r, ui.theme.px(12), true);

    const pad = ui.theme.px(12);
    var y = r.y + ui.theme.px(10);
    var buf: [128]u8 = undefined;

    const avg_f = hist.avgFrameMs();
    const avg_g = hist.avgGpuMs();
    const fps = 1000.0 / @max(avg_f, 0.05);

    const hdr = std.fmt.bufPrint(&buf, "RASTER 3D  •  {d:.0} fps  •  GPU {d:.2}ms", .{ fps, avg_g }) catch "RASTER 3D";
    ui.dl.text(atlas, r.x + pad, y, ui.theme.px(11.5), hdr, ui.theme.accent);
    y += ui.theme.px(18);

    const l1 = std.fmt.bufPrint(&buf, "{d}×{d} ({d}x MSAA)  •  Frame {d:.2}ms", .{ fb_w, fb_h, msaa_samples, avg_f }) catch "";
    ui.dl.text(atlas, r.x + pad, y, ui.theme.px(11), l1, ui.theme.text);
    y += ui.theme.px(16);

    const l2 = std.fmt.bufPrint(&buf, "{d} tris (1 draw)  •  {d} world quads", .{ tri_count, quad_count }) catch "";
    ui.dl.text(atlas, r.x + pad, y, ui.theme.px(11), l2, ui.theme.text_muted);
    y += ui.theme.px(18);

    const graph_r = Rect{
        .x = r.x + pad,
        .y = y,
        .w = w - pad * 2.0,
        .h = (r.y + r.h) - y - ui.theme.px(10),
    };
    ui.dl.roundedRect(graph_r, m.Vec4.init(0, 0, 0, 0.30), ui.theme.px(6), ui.theme.border, 1.0, 0);

    const max_ms: f32 = 18.0;
    const n = hist.filled;
    if (n >= 2) {
        const dx = (graph_r.w - 4.0) / @as(f32, @floatFromInt(hist.frame_ms.len - 1));
        const start = if (hist.filled < hist.frame_ms.len) 0 else hist.cursor;
        for (0..n - 1) |i| {
            const idx0 = (start + i) % hist.frame_ms.len;
            const idx1 = (start + i + 1) % hist.frame_ms.len;
            const x0 = graph_r.x + 2.0 + @as(f32, @floatFromInt(i)) * dx;
            const x1 = x0 + dx;

            const gy0 = graph_r.y + graph_r.h - m.clamp(hist.gpu_ms[idx0] / max_ms, 0, 1) * (graph_r.h - 4.0) - 2.0;
            const gy1 = graph_r.y + graph_r.h - m.clamp(hist.gpu_ms[idx1] / max_ms, 0, 1) * (graph_r.h - 4.0) - 2.0;
            ui.dl.line(x0, gy0, x1, gy1, 1.6, ui.theme.accent);
        }
    }
}

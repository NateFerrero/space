const std = @import("std");
const Allocator = std.mem.Allocator;
const m = @import("math.zig");
const cam_mod = @import("camera.zig");
const Camera = cam_mod.Camera;
const CameraBasis = cam_mod.CameraBasis;
const Pose = cam_mod.Pose;
const model = @import("scene/model.zig");
const state_mod = @import("scene/state.zig");
const protocol_mod = @import("protocol.zig");
const UiCtx = @import("ui/core.zig").UiCtx;
const Rect = @import("ui/draw.zig").Rect;
const FontAtlas = @import("ui/font.zig").FontAtlas;

pub fn isControlInteractive(ctrl: *const model.ControlDef) bool {
    return switch (ctrl.kind) {
        .portal => ctrl.target_scene.len > 0 or ctrl.locked_computer.len > 0 or ctrl.locked_hint.len > 0,
        .computer => ctrl.target_computer.len > 0,
        .action => ctrl.set_var.len > 0 or ctrl.toggle_var.len > 0,
        .summon => ctrl.addon.len > 0,
    };
}

/// Live add-on link flags (published by `scene/addon.zig` as non-persistent state vars).
const SummonView = struct {
    loading: bool = false,
    ready: bool = false,
    rejected: bool = false,
    offline: bool = false,
    pct: u32 = 0,
};

fn linkFlag(st: *const state_mod.StateStore, link: []const u8, comptime suffix: []const u8) f32 {
    var buf: [96]u8 = undefined;
    const key = std.fmt.bufPrint(&buf, "{s}" ++ suffix, .{link}) catch return 0.0;
    return st.get(key);
}

fn summonView(ctrl: *const model.ControlDef, state_opt: ?*const state_mod.StateStore) SummonView {
    if (ctrl.kind != .summon or ctrl.addon.len == 0) return .{};
    const st = state_opt orelse return .{};
    const prog = m.clamp(linkFlag(st, ctrl.addon, "_progress"), 0.0, 1.0);
    return .{
        .loading = linkFlag(st, ctrl.addon, "_loading") >= 0.5,
        .ready = linkFlag(st, ctrl.addon, "_ready") >= 0.5,
        .rejected = linkFlag(st, ctrl.addon, "_rejected") >= 0.5,
        .offline = linkFlag(st, ctrl.addon, "_offline") >= 0.5,
        .pct = @intFromFloat(@round(prog * 100.0)),
    };
}

pub const ProjectedControl = struct {
    ctrl_idx: usize,
    anchor_x: f32,
    anchor_y: f32,
    card_rect: Rect,
    distance: f32,
    hovered: bool,
};

pub fn projectControl(
    ctrl: *const model.ControlDef,
    ctrl_idx: usize,
    cam: CameraBasis,
    logical_w: f32,
    logical_h: f32,
    theme_scale: f32,
    probe_x: f32,
    probe_y: f32,
) ?ProjectedControl {
    const delta = ctrl.pos.sub(cam.pos);
    const dist = delta.len();
    if (dist < 0.14 or dist > ctrl.max_distance) return null;

    if (ctrl.normal.lenSq() > 0.01) {
        const n = ctrl.normal.normalize();
        if (cam.pos.sub(ctrl.pos).dot(n) < -0.18) return null;
    }

    if (delta.dot(cam.fwd) <= 0.12) return null;

    const aspect = logical_w / @max(logical_h, 1.0);
    const vp = cam.viewProj(aspect);
    const clip = vp.mulVec4(m.Vec4.fromVec3(ctrl.pos, 1.0));
    if (clip.w <= 0.12) return null;

    const ndc_x = clip.x / clip.w;
    const ndc_y = clip.y / clip.w;
    if (@abs(ndc_x) > 1.10 or @abs(ndc_y) > 1.10) return null;

    const ax = (ndc_x * 0.5 + 0.5) * logical_w;
    const ay = (0.5 - ndc_y * 0.5) * logical_h;

    const sc = m.clamp(theme_scale, 0.75, 2.2);
    const cw = 268.0 * sc;
    const ch = 54.0 * sc;
    const pad_x = 18.0 * sc;
    const pad_top = 56.0 * sc;
    const pad_bot = 66.0 * sc;

    const off_x = ctrl.card_offset.x * sc;
    const off_y = ctrl.card_offset.y * sc;
    const rx = m.clamp(ax + off_x - cw * 0.5, pad_x, @max(logical_w - pad_x - cw, pad_x));
    const ry = m.clamp(ay + off_y - ch * 0.5, pad_top, @max(logical_h - pad_bot - ch, pad_top));
    const card = Rect{ .x = rx, .y = ry, .w = cw, .h = ch };
    const near_anchor = std.math.hypot(probe_x - ax, probe_y - ay) <= (36.0 * sc);

    return .{
        .ctrl_idx = ctrl_idx,
        .anchor_x = ax,
        .anchor_y = ay,
        .card_rect = card,
        .distance = dist,
        .hovered = near_anchor,
    };
}

/// When set, only controls whose `.scope` equals this string are drawn or triggered.
/// `null` disables the filter (tools and tests). `""` is the host scene.
pub var active_scope: ?[]const u8 = null;

fn inActiveScope(ctrl: *const model.ControlDef) bool {
    const scope = active_scope orelse return true;
    return std.mem.eql(u8, ctrl.scope, scope);
}

pub fn findHoveredControl(
    controls: []const model.ControlDef,
    cam: CameraBasis,
    logical_w: f32,
    logical_h: f32,
    theme_scale: f32,
    probe_x: f32,
    probe_y: f32,
) ?usize {
    var best_idx: ?usize = null;
    var best_dist: f32 = 1e9;
    for (controls, 0..) |*ctrl, idx| {
        if (!isControlInteractive(ctrl) or !inActiveScope(ctrl)) continue;
        if (projectControl(ctrl, idx, cam, logical_w, logical_h, theme_scale, probe_x, probe_y)) |pc| {
            if (pc.hovered and pc.distance < best_dist) {
                best_dist = pc.distance;
                best_idx = idx;
            }
        }
    }
    return best_idx;
}

pub fn drawFloatingControls(
    ui: *UiCtx,
    atlas: *const FontAtlas,
    controls: []const model.ControlDef,
    cam: CameraBasis,
    probe_x: f32,
    probe_y: f32,
    pointer_locked: bool,
    anim_time: f32,
) ?usize {
    return drawFloatingControlsEx(ui, atlas, controls, cam, probe_x, probe_y, pointer_locked, anim_time, null, null);
}

pub fn drawFloatingControlsEx(
    ui: *UiCtx,
    atlas: *const FontAtlas,
    controls: []const model.ControlDef,
    cam: CameraBasis,
    probe_x: f32,
    probe_y: f32,
    pointer_locked: bool,
    anim_time: f32,
    state_opt: ?*const state_mod.StateStore,
    protocol_target_idx: ?usize,
) ?usize {
    const hovered_idx = findHoveredControl(
        controls,
        cam,
        ui.viewport_w,
        ui.viewport_h,
        ui.theme.scale,
        probe_x,
        probe_y,
    );

    const pulse = 0.5 + 0.5 * @sin(anim_time * 3.4);

    for (controls, 0..) |*ctrl, idx| {
        if (!isControlInteractive(ctrl) or !inActiveScope(ctrl)) continue;
        const pc = projectControl(
            ctrl,
            idx,
            cam,
            ui.viewport_w,
            ui.viewport_h,
            ui.theme.scale,
            probe_x,
            probe_y,
        ) orelse continue;

        const is_hot = (hovered_idx != null and hovered_idx.? == idx);
        const is_proto_target = (protocol_target_idx != null and protocol_target_idx.? == idx);
        const dist_fade = m.smoothstep(ctrl.max_distance, ctrl.max_distance * 0.76, pc.distance);
        const alpha = m.clamp(dist_fade, 0.0, 1.0);
        if (alpha < 0.03) continue;

        const unlocked = if (state_opt) |st| st.isSatisfied(ctrl.requires) else (ctrl.requires.len == 0);
        const sv = summonView(ctrl, state_opt);
        const is_stateful_toggle = (ctrl.kind == .action and ctrl.toggle_var.len > 0 and
            (ctrl.off_prompt.len > 0 or ctrl.off_label.len > 0 or ctrl.default_value != null)) or
            (ctrl.kind == .summon and sv.ready and ctrl.toggle_var.len > 0);
        const toggle_def = ctrl.default_value orelse 0.0;
        const is_toggled_on = if (ctrl.toggle_var.len > 0) blk: {
            const cur = if (state_opt) |st| st.getOrDefault(ctrl.toggle_var, toggle_def) else toggle_def;
            break :blk cur >= 0.5;
        } else false;
        const is_done = if (state_opt) |st|
            ((ctrl.kind == .action and ctrl.set_var.len > 0 and ctrl.toggle_var.len == 0 and st.get(ctrl.set_var) >= 0.5) or
                (ctrl.kind == .summon and sv.ready and !sv.rejected and
                    (if (ctrl.toggle_var.len > 0)
                        !is_toggled_on
                    else
                        (ctrl.set_var.len == 0 or st.getOrDefault(ctrl.set_var, 0.0) == ctrl.set_value))))
        else
            false;

        const accent_col = if (!unlocked or sv.rejected)
            m.Vec4.init(0.95, 0.44, 0.22, 1.0)
        else if (sv.loading)
            m.Vec4.init(0.30, 0.86, 0.98, 1.0)
        else if (is_done)
            m.Vec4.init(0.30, 0.90, 0.54, 1.0)
        else if (ctrl.kind == .computer)
            m.Vec4.init(0.30, 0.86, 0.98, 1.0)
        else if (is_stateful_toggle and !is_toggled_on and !is_hot)
            ui.theme.accent.lerp(ui.theme.text_muted, 0.35)
        else
            ui.theme.accent;

        const r = pc.card_rect;
        if (!is_hot) {
            // Collapsed marker only until the cursor/crosshair approaches it.
            const ring_r = ui.theme.px(if (is_proto_target) (12.0 + 2.5 * pulse) else (9.5 + 1.5 * pulse));
            const dot_r = ui.theme.px(if (is_proto_target) 4.2 else 3.4);
            const border_a: f32 = if (is_proto_target) 0.92 else 0.72;
            ui.dl.circle(
                pc.anchor_x,
                pc.anchor_y,
                ring_r,
                m.Vec4.init(0.08, 0.09, 0.11, 0.55 * alpha),
                accent_col.withAlpha(border_a * alpha),
                if (is_proto_target) 1.75 else 1.35,
            );
            ui.dl.circle(
                pc.anchor_x,
                pc.anchor_y,
                dot_r,
                accent_col.withAlpha(0.95 * alpha),
                m.Vec4{},
                0,
            );
            continue;
        }
        ui.registerSurface(r);

        // If card was clamped or offset away from the 3D anchor, draw a crisp framing ring + tether to card edge
        const near_x = m.clamp(pc.anchor_x, r.x, r.x + r.w);
        const near_y = m.clamp(pc.anchor_y, r.y, r.y + r.h);
        const dx = near_x - pc.anchor_x;
        const dy = near_y - pc.anchor_y;
        const edge_dist = std.math.hypot(dx, dy);
        if (edge_dist > ui.theme.px(12)) {
            const ring_r = ui.theme.px(if (is_hot) 9.5 else 7.5);
            if (edge_dist > ring_r + 2.0) {
                const inv_d = 1.0 / edge_dist;
                ui.dl.line(
                    pc.anchor_x + dx * inv_d * ring_r,
                    pc.anchor_y + dy * inv_d * ring_r,
                    near_x,
                    near_y,
                    ui.theme.px(if (is_hot) 1.8 else 1.4),
                    accent_col.withAlpha((if (is_hot) @as(f32, 0.88) else @as(f32, 0.58)) * alpha),
                );
            }
            ui.dl.circle(
                pc.anchor_x,
                pc.anchor_y,
                ring_r,
                accent_col.withAlpha((if (is_hot) @as(f32, 0.16) else @as(f32, 0.08)) * alpha),
                accent_col.withAlpha((if (is_hot) @as(f32, 0.96) else @as(f32, 0.76)) * alpha),
                if (is_hot) 1.8 else 1.4,
            );
        } else {
            // Subtle diegetic halo ring behind the floating control
            const ring_r = ui.theme.px(if (is_hot) 34.0 else if (is_proto_target) (31.0 + 5.0 * pulse) else (27.0 + 3.0 * pulse));
            ui.dl.circle(
                pc.anchor_x,
                pc.anchor_y,
                ring_r,
                accent_col.withAlpha((if (is_hot) @as(f32, 0.16) else if (is_proto_target) @as(f32, 0.14) else @as(f32, 0.06)) * alpha),
                m.Vec4{},
                0,
            );
        }

        const bg = if (is_hot)
            m.Vec4.init(0.13, 0.14, 0.16, 0.97 * alpha)
        else
            ui.theme.surface_hud.withAlpha(0.89 * alpha);

        const border_col = if (is_hot)
            accent_col.withAlpha(0.98 * alpha)
        else if (is_proto_target)
            accent_col.withAlpha((0.62 + 0.34 * pulse) * alpha)
        else
            accent_col.withAlpha((0.38 + 0.24 * pulse) * alpha);

        const border_w: f32 = if (is_hot) 2.0 else if (is_proto_target) 1.65 else 1.25;
        const shadow: f32 = if (is_hot) 18.0 else 11.0;

        ui.dl.roundedRect(r, bg, ui.theme.px(12), border_col, border_w, shadow);

        // Active protocol waypoint tag above the card
        if (is_proto_target) {
            const is_ready_portal = (ctrl.kind == .portal and unlocked);
            const pill_col = if (is_ready_portal) m.Vec4.init(0.28, 0.90, 0.54, 1.0) else accent_col;
            const pill_txt = if (is_ready_portal) "UNSEALED" else "NEXT STEP";
            const tag_w = ui.theme.px(92);
            const tag_h = ui.theme.px(17);
            const tag_r = Rect{
                .x = r.x + ui.theme.px(10),
                .y = r.y - tag_h - ui.theme.px(3),
                .w = tag_w,
                .h = tag_h,
            };
            ui.dl.roundedRect(tag_r, pill_col.withAlpha(0.94 * alpha), ui.theme.px(5), m.Vec4{}, 0, 0);
            ui.dl.textInRect(atlas, tag_r, ui.theme.px(9.2), pill_txt, ui.theme.accent_fg.withAlpha(alpha), .center);
        }

        // Left tactile keycap / status badge inside the floating control
        const key_w = ui.theme.px(58);
        const key_h = r.h - ui.theme.px(16);
        const key_r = Rect{
            .x = r.x + ui.theme.px(9),
            .y = r.y + ui.theme.px(8),
            .w = key_w,
            .h = key_h,
        };
        const key_bg = if (is_hot)
            accent_col.withAlpha(alpha)
        else
            ui.theme.control_bg.withAlpha(0.92 * alpha);
        const key_fg = if (is_hot)
            ui.theme.accent_fg.withAlpha(alpha)
        else
            accent_col.withAlpha(0.95 * alpha);
        const key_bdr = if (is_hot)
            ui.theme.text.withAlpha(0.35 * alpha)
        else
            ui.theme.border.withAlpha(0.28 * alpha);

        const badge_str = if (!unlocked)
            "SEALED"
        else if (sv.rejected)
            "DENIED"
        else if (sv.loading)
            "LOAD"
        else if (is_stateful_toggle and ctrl.kind == .summon and is_toggled_on)
            "CLOSED"
        else if (is_done)
            (if (ctrl.kind == .summon and ctrl.done_badge.len > 0) ctrl.done_badge else "DONE")
        else if (is_stateful_toggle and ctrl.kind == .summon)
            "OPEN"
        else if (ctrl.kind == .computer)
            (if (is_hot) "SPACE" else "TERM")
        else
            "SPACE";

        ui.dl.roundedRect(key_r, key_bg, ui.theme.px(7), key_bdr, 1.0, 0);
        ui.dl.textInRect(atlas, key_r, ui.theme.px(10.0), badge_str, key_fg, .center);

        // Right two-line label + prompt
        const tx = key_r.x + key_r.w + ui.theme.px(10);
        const top_y = r.y + ui.theme.px(9);
        const bot_y = r.y + ui.theme.px(29);

        var toggle_lbl_buf: [112]u8 = undefined;
        const disp_label = if (!unlocked and ctrl.locked_label.len > 0)
            ctrl.locked_label
        else if (sv.loading)
            (std.fmt.bufPrint(&toggle_lbl_buf, "{s} • {d}%", .{ ctrl.label, sv.pct }) catch ctrl.label)
        else if ((sv.rejected or (sv.offline and !sv.ready)) and ctrl.off_label.len > 0)
            ctrl.off_label
        else if (is_done and ctrl.done_label.len > 0)
            ctrl.done_label
        else if (is_stateful_toggle) blk: {
            if (!is_toggled_on and ctrl.off_label.len > 0) break :blk ctrl.off_label;
            if (is_toggled_on and ctrl.on_label.len > 0) break :blk ctrl.on_label;
            if (ctrl.kind == .summon) {
                var closed_buf: [112]u8 = undefined;
                break :blk std.fmt.bufPrint(&closed_buf, "{s} • CLOSED", .{ctrl.label}) catch ctrl.label;
            }
            const st_tag = if (is_toggled_on) "ON" else "OFF";
            break :blk std.fmt.bufPrint(&toggle_lbl_buf, "{s} • {s}", .{ ctrl.label, st_tag }) catch ctrl.label;
        } else ctrl.label;

        const disp_prompt = if (!unlocked)
            (if (ctrl.locked_prompt.len > 0) ctrl.locked_prompt else "View Protocol")
        else if (sv.rejected)
            "Rejected"
        else if (sv.loading)
            "Loading…"
        else if (sv.offline and !sv.ready and ctrl.off_prompt.len > 0)
            ctrl.off_prompt
        else if (is_stateful_toggle and ctrl.kind == .summon)
            (if (is_toggled_on) ctrl.prompt else (if (ctrl.off_prompt.len > 0) ctrl.off_prompt else "Close Door"))
        else if (is_done and ctrl.done_prompt.len > 0)
            ctrl.done_prompt
        else if (is_stateful_toggle and !is_toggled_on and ctrl.off_prompt.len > 0)
            ctrl.off_prompt
        else
            ctrl.prompt;

        if (is_hot) {
            var prompt_buf: [96]u8 = undefined;
            const prompt_s = std.fmt.bufPrint(&prompt_buf, "{s}  >>", .{disp_prompt}) catch disp_prompt;
            ui.dl.text(atlas, tx, top_y, ui.theme.px(11.8), prompt_s, ui.theme.text.withAlpha(alpha));
            ui.dl.text(atlas, tx, bot_y, ui.theme.px(10.0), disp_label, accent_col.withAlpha(0.96 * alpha));

            // Simple user instructions strip when hovering tech/computer/door!
            if (ctrl.instructions.len > 0) {
                const tip_w = @max(r.w + ui.theme.px(48), ui.theme.px(286));
                const tip_pad = ui.theme.px(9);
                const txt_h = protocol_mod.drawWrappedText(
                    null,
                    atlas,
                    0,
                    0,
                    tip_w - tip_pad * 2.0,
                    ui.theme.px(10.2),
                    ui.theme.px(14.2),
                    ctrl.instructions,
                    m.Vec4{},
                );
                const tip_h = txt_h + tip_pad * 1.6;
                const tip_x = m.clamp(r.x + (r.w - tip_w) * 0.5, ui.theme.px(14), @max(ui.viewport_w - tip_w - ui.theme.px(14), ui.theme.px(14)));
                const prefer_below = (r.y + r.h + ui.theme.px(6) + tip_h < ui.viewport_h - ui.theme.px(62));
                const tip_y = if (prefer_below)
                    r.y + r.h + ui.theme.px(6)
                else
                    r.y - tip_h - ui.theme.px(6);
                const tip_r = Rect{ .x = tip_x, .y = tip_y, .w = tip_w, .h = tip_h };
                ui.dl.roundedRect(
                    tip_r,
                    m.Vec4.init(0.08, 0.09, 0.11, 0.95 * alpha),
                    ui.theme.px(8),
                    accent_col.withAlpha(0.55 * alpha),
                    1.0,
                    10.0,
                );
                _ = protocol_mod.drawWrappedText(
                    ui,
                    atlas,
                    tip_r.x + tip_pad,
                    tip_r.y + tip_pad * 0.8,
                    tip_w - tip_pad * 2.0,
                    ui.theme.px(10.2),
                    ui.theme.px(14.2),
                    ctrl.instructions,
                    ui.theme.text.withAlpha(0.96 * alpha),
                );
            }
        } else {
            ui.dl.text(atlas, tx, top_y, ui.theme.px(11.4), disp_label, ui.theme.text.withAlpha(0.96 * alpha));
            var hint_buf: [96]u8 = undefined;
            const hint = if (!unlocked)
                "Space / Click • Protocol"
            else if (ctrl.hint.len > 0) blk: {
                const prefix = if (pointer_locked) "Aim + Space • " else "Hover + Space • ";
                break :blk std.fmt.bufPrint(&hint_buf, "{s}{s}", .{ prefix, ctrl.hint }) catch ctrl.hint;
            } else if (ctrl.kind == .computer)
                (if (pointer_locked) "Aim + Space • Terminal" else "Space / Click • Terminal")
            else if (ctrl.kind == .action)
                (if (is_done) "Status • Nominal" else "Space / Click • Operate")
            else if (ctrl.kind == .summon)
                (if (sv.loading) "Loading • stand by" else if (is_done) "Status • Connected" else if (pointer_locked) "Aim + Space • Summon" else "Space / Click • Summon")
            else
                (if (pointer_locked) "Aim + Space to enter" else "Space / Click to enter");
            ui.dl.text(atlas, tx, bot_y, ui.theme.px(9.8), hint, ui.theme.text_muted.withAlpha(0.90 * alpha));
        }
    }

    return hovered_idx;
}

pub const TransitionPhase = enum {
    cutscene_out,
    loading,
    cutscene_in,
};

pub const StepOutcome = enum {
    keep_playing,
    ready_to_load,
    finished,
};

pub const SceneTransition = struct {
    pub const OUT_DURATION: f32 = 0.62;
    pub const PLASMA_OUT_DURATION: f32 = 1.35;
    pub const LOAD_DURATION: f32 = 0.42;
    pub const IN_DURATION: f32 = 0.54;

    gpa: Allocator,
    phase: TransitionPhase = .cutscene_out,
    phase_time: f32 = 0.0,
    total_time: f32 = 0.0,

    target_path: []u8,
    target_spawn: []u8,
    title: []u8,
    subtitle: []u8,
    target_basename: []const u8 = "",

    depart_start_pose: Pose,
    depart_door_pose: Pose,
    /// Optional mid waypoint for plasma-skin pierce (skiff entry corridor).
    pierce_mid_pose: ?Pose = null,
    arrival_start_pose: Pose = .{},
    arrival_end_pose: Pose = .{},

    loading_frame_rendered: bool = false,
    scene_swapped: bool = false,
    cache_hit: bool = false,
    cached_count: usize = 0,

    fn outDuration(self: *const SceneTransition) f32 {
        return if (self.pierce_mid_pose != null) PLASMA_OUT_DURATION else OUT_DURATION;
    }

    pub fn start(
        gpa: Allocator,
        ctrl: *const model.ControlDef,
        resolved_path: []const u8,
        current_pose: Pose,
        from_scene_name: []const u8,
    ) !SceneTransition {
        const tp = try gpa.dupe(u8, resolved_path);
        errdefer gpa.free(tp);
        const ts = try gpa.dupe(u8, ctrl.target_spawn);
        errdefer gpa.free(ts);

        const ttl_src = if (ctrl.cutscene_title.len > 0) ctrl.cutscene_title else "BULKHEAD TRANSIT // AIRLOCK";
        const ttl = try gpa.dupe(u8, ttl_src);
        errdefer gpa.free(ttl);

        var sub_buf: [192]u8 = undefined;
        const sub_src = if (ctrl.cutscene_subtitle.len > 0)
            ctrl.cutscene_subtitle
        else
            (std.fmt.bufPrint(&sub_buf, "{s}  >>  {s}", .{ from_scene_name, ctrl.label }) catch ctrl.label);
        const sub = try gpa.dupe(u8, sub_src);
        errdefer gpa.free(sub);

        // Hangar egress keeps the eye in the cockpit; the next scene continues the flight.
        const door_pose = if (std.mem.indexOf(u8, ttl_src, "HANGAR EGRESS") != null)
            current_pose
        else if (ctrl.has_cutscene_cam)
            Pose.fromLookAt(ctrl.cutscene_cam_pos, ctrl.cutscene_cam_target, ctrl.cutscene_fov_deg)
        else blk: {
            const n = if (ctrl.normal.lenSq() > 0.01)
                ctrl.normal.normalize()
            else
                current_pose.pos.sub(ctrl.pos).normalize();
            const eye = ctrl.pos.add(n.scale(1.32)).add(m.Vec3.init(0, 0.08, 0));
            break :blk Pose.fromLookAt(eye, ctrl.pos, ctrl.cutscene_fov_deg);
        };

        // Plasma-skin pierce: hold a mid waypoint that punches through the shield with a FOV kick.
        const pierce_mid: ?Pose = if (std.mem.indexOf(u8, ttl_src, "PLASMA") != null) blk: {
            const mid_eye = current_pose.pos.lerp(door_pose.pos, 0.58);
            const mid_tgt = current_pose.target.lerp(door_pose.target, 0.72);
            var mid = Pose.fromLookAt(mid_eye, mid_tgt, @min(door_pose.fov_deg, 34.0));
            mid.fov_deg = 32.0;
            break :blk mid;
        } else null;

        return .{
            .gpa = gpa,
            .target_path = tp,
            .target_spawn = ts,
            .title = ttl,
            .subtitle = sub,
            .target_basename = std.fs.path.basename(tp),
            .depart_start_pose = current_pose,
            .depart_door_pose = door_pose,
            .pierce_mid_pose = pierce_mid,
        };
    }

    pub fn deinit(self: *SceneTransition) void {
        self.gpa.free(self.target_path);
        self.gpa.free(self.target_spawn);
        self.gpa.free(self.title);
        self.gpa.free(self.subtitle);
    }

    pub fn markLoadingFrameRendered(self: *SceneTransition) void {
        if (self.phase == .loading) {
            self.loading_frame_rendered = true;
        }
    }

    pub fn onSceneLoaded(
        self: *SceneTransition,
        dest_scene: *const model.Scene,
        camera: *Camera,
        was_cache_hit: bool,
        inactive_cached_count: usize,
    ) void {
        self.scene_swapped = true;
        self.cache_hit = was_cache_hit;
        self.cached_count = inactive_cached_count;

        if (self.target_spawn.len > 0) {
            if (dest_scene.findSpawn(self.target_spawn)) |sp| {
                camera.setFromSpec(sp.camera, true);
                self.arrival_end_pose = camera.cur_pose;
                if (sp.has_entry_pose) {
                    self.arrival_start_pose = Pose.fromAngles(
                        sp.entry_pos,
                        sp.entry_yaw_deg,
                        sp.entry_pitch_deg,
                        sp.camera.fov_deg,
                    );
                } else {
                    const fwd = cam_mod.lookForward(self.arrival_end_pose.yaw, 0.0);
                    self.arrival_start_pose = self.arrival_end_pose;
                    self.arrival_start_pose.pos = self.arrival_end_pose.pos.sub(fwd.scale(0.55));
                }
                camera.cur_pose = self.arrival_start_pose;
                return;
            }
        }

        camera.setFromSpec(dest_scene.camera, true);
        self.arrival_end_pose = camera.cur_pose;
        const fwd = cam_mod.lookForward(self.arrival_end_pose.yaw, 0.0);
        self.arrival_start_pose = self.arrival_end_pose;
        self.arrival_start_pose.pos = self.arrival_end_pose.pos.sub(fwd.scale(0.50));
        camera.cur_pose = self.arrival_start_pose;
    }

    pub fn step(self: *SceneTransition, dt: f32, camera: *Camera, out_scene_brightness: *f32) StepOutcome {
        self.phase_time += dt;
        self.total_time += dt;

        switch (self.phase) {
            .cutscene_out => {
                const dur = self.outDuration();
                const u = m.clamp(self.phase_time / dur, 0.0, 1.0);
                if (self.pierce_mid_pose) |mid| {
                    // Approach → skin contact → punch through corridor
                    if (u < 0.42) {
                        const t = m.smoothstep(0.0, 1.0, u / 0.42);
                        camera.cur_pose = Pose.lerp(self.depart_start_pose, mid, t);
                    } else {
                        const t = m.smoothstep(0.0, 1.0, (u - 0.42) / 0.58);
                        camera.cur_pose = Pose.lerp(mid, self.depart_door_pose, t);
                    }
                    camera.goal_pose = camera.cur_pose;
                    // Cyan plasma flash at the pierce, then dive to black
                    const flash = m.smoothstep(0.36, 0.48, u) * (1.0 - m.smoothstep(0.52, 0.72, u));
                    const dim = m.lerp(1.0, 0.05, m.smoothstep(0.55, 1.0, u));
                    out_scene_brightness.* = dim + flash * 1.55;
                } else {
                    const cam_t = m.smoothstep(0.0, 0.78, u);
                    camera.cur_pose = Pose.lerp(self.depart_start_pose, self.depart_door_pose, cam_t);
                    camera.goal_pose = camera.cur_pose;
                    out_scene_brightness.* = m.lerp(1.0, 0.06, m.smoothstep(0.32, 1.0, u));
                }

                if (self.phase_time >= dur) {
                    self.phase = .loading;
                    self.phase_time = 0.0;
                    self.loading_frame_rendered = false;
                }
                return .keep_playing;
            },
            .loading => {
                out_scene_brightness.* = 0.05;
                if (!self.scene_swapped) {
                    camera.cur_pose = self.depart_door_pose;
                    camera.goal_pose = self.depart_door_pose;
                    if (self.loading_frame_rendered) {
                        return .ready_to_load;
                    }
                    return .keep_playing;
                } else {
                    camera.cur_pose = self.arrival_start_pose;
                    camera.goal_pose = self.arrival_end_pose;
                    if (self.phase_time >= LOAD_DURATION) {
                        self.phase = .cutscene_in;
                        self.phase_time = 0.0;
                    }
                    return .keep_playing;
                }
            },
            .cutscene_in => {
                const u = m.clamp(self.phase_time / IN_DURATION, 0.0, 1.0);
                const ease_u = m.smoothstep(0.0, 1.0, u);
                camera.cur_pose = Pose.lerp(self.arrival_start_pose, self.arrival_end_pose, ease_u);
                camera.goal_pose = self.arrival_end_pose;
                out_scene_brightness.* = m.lerp(0.06, 1.0, m.smoothstep(0.0, 0.85, u));

                if (self.phase_time >= IN_DURATION) {
                    camera.cur_pose = self.arrival_end_pose;
                    camera.goal_pose = self.arrival_end_pose;
                    out_scene_brightness.* = 1.0;
                    return .finished;
                }
                return .keep_playing;
            },
        }
    }

    pub fn overallProgress(self: *const SceneTransition) f32 {
        return switch (self.phase) {
            .cutscene_out => 0.36 * m.clamp(self.phase_time / self.outDuration(), 0.0, 1.0),
            .loading => 0.36 + 0.34 * m.clamp(self.phase_time / LOAD_DURATION, 0.0, 1.0),
            .cutscene_in => 0.70 + 0.30 * m.clamp(self.phase_time / IN_DURATION, 0.0, 1.0),
        };
    }

    pub fn drawOverlay(self: *const SceneTransition, ui: *UiCtx, atlas: *const FontAtlas) void {
        const vw = ui.viewport_w;
        const vh = ui.viewport_h;

        const out_u = self.phase_time / self.outDuration();
        const veil_alpha: f32 = switch (self.phase) {
            .cutscene_out => blk: {
                if (self.pierce_mid_pose != null) {
                    // Thin cyan wash at the pierce, then opaque veil
                    const pierce = m.smoothstep(0.40, 0.55, out_u) * (1.0 - m.smoothstep(0.58, 0.78, out_u));
                    break :blk m.smoothstep(0.55, 1.0, out_u) * 0.94 + pierce * 0.22;
                }
                break :blk m.smoothstep(0.38, 1.0, out_u) * 0.94;
            },
            .loading => 0.94,
            .cutscene_in => (1.0 - m.smoothstep(0.0, 0.52, self.phase_time / IN_DURATION)) * 0.94,
        };
        if (veil_alpha > 0.01) {
            const veil_col = if (self.pierce_mid_pose != null and self.phase == .cutscene_out and out_u < 0.72)
                m.Vec4.init(0.08, 0.32, 0.48, veil_alpha)
            else
                m.Vec4.init(0.035, 0.042, 0.058, veil_alpha);
            ui.dl.roundedRect(
                .{ .x = 0, .y = 0, .w = vw, .h = vh },
                veil_col,
                0,
                m.Vec4{},
                0,
                0,
            );
        }

        // Cinematic widescreen letterbox bars (slide in on pause/cutscene, retract on arrival)
        const bar_factor: f32 = switch (self.phase) {
            .cutscene_out => m.smoothstep(0.0, 0.45, out_u),
            .loading => 1.0,
            .cutscene_in => 1.0 - m.smoothstep(0.42, 1.0, self.phase_time / IN_DURATION),
        };
        const max_bar_h = ui.theme.px(54);
        const bar_h = max_bar_h * bar_factor;
        if (bar_h > 1.0) {
            const bar_col = m.Vec4.init(0.02, 0.024, 0.032, 0.96);
            ui.dl.roundedRect(.{ .x = 0, .y = 0, .w = vw, .h = bar_h }, bar_col, 0, m.Vec4{}, 0, 0);
            ui.dl.roundedRect(.{ .x = 0, .y = vh - bar_h, .w = vw, .h = bar_h }, bar_col, 0, m.Vec4{}, 0, 0);

            const rule_a = 0.45 * bar_factor;
            ui.dl.line(0, bar_h, vw, bar_h, 1.0, ui.theme.accent.withAlpha(rule_a));
            ui.dl.line(0, vh - bar_h, vw, vh - bar_h, 1.0, ui.theme.accent.withAlpha(rule_a));

            if (bar_factor > 0.65) {
                const txt_a = m.smoothstep(0.65, 1.0, bar_factor);
                const top_tag = switch (self.phase) {
                    .cutscene_out => if (self.pierce_mid_pose != null) "PLASMA SKIN // PIERCING" else "PAUSED // BULKHEAD CUTSCENE",
                    .loading => "PAUSED // LOADING WORKSPACE",
                    .cutscene_in => "TRANSIT COMPLETE // ENTERING",
                };
                const top_r = Rect{ .x = ui.theme.px(22), .y = 0, .w = vw - ui.theme.px(44), .h = bar_h };
                ui.dl.textInRect(atlas, top_r, ui.theme.px(11.0), top_tag, ui.theme.accent.withAlpha(txt_a), .left);
                ui.dl.textInRect(atlas, top_r, ui.theme.px(11.0), "ORBITAL RING DEEP-89 • SECTOR TRANSIT", ui.theme.text_muted.withAlpha(txt_a), .right);
            }
        }

        // Fixed Transition Schematic & Loading Card
        const card_alpha: f32 = switch (self.phase) {
            .cutscene_out => m.smoothstep(0.18, 0.72, out_u),
            .loading => 1.0,
            .cutscene_in => 1.0 - m.smoothstep(0.05, 0.62, self.phase_time / IN_DURATION),
        };
        if (card_alpha > 0.02) {
            const cw = @min(ui.theme.px(472), vw - ui.theme.px(40));
            const ch = ui.theme.px(208);
            const card = Rect{
                .x = (vw - cw) * 0.5,
                .y = (vh - ch) * 0.5,
                .w = cw,
                .h = ch,
            };
            ui.dl.roundedRect(
                card,
                ui.theme.surface.withAlpha(0.95 * card_alpha),
                ui.theme.px(14),
                ui.theme.accent.withAlpha(0.55 * card_alpha),
                1.5,
                22.0,
            );

            // Animated sliding bulkhead doors vector diagram
            const prog = self.overallProgress();
            const door_open = m.smoothstep(0.15, 0.85, prog);
            const dw = ui.theme.px(136);
            const dh = ui.theme.px(62);
            const dx = card.x + (card.w - dw) * 0.5;
            const dy = card.y + ui.theme.px(18);
            const frame_r = Rect{ .x = dx, .y = dy, .w = dw, .h = dh };

            // Corridor interior glow behind parting doors
            ui.dl.roundedRect(
                frame_r,
                m.Vec4.init(0.06, 0.09, 0.13, 0.95 * card_alpha),
                ui.theme.px(6),
                ui.theme.border.withAlpha(0.35 * card_alpha),
                1.2,
                0,
            );
            // Perspective guide rails inside doorway
            const mid_x = dx + dw * 0.5;
            const horizon_y = dy + dh * 0.44;
            ui.dl.line(dx + ui.theme.px(14), dy + dh - ui.theme.px(4), mid_x - ui.theme.px(12), horizon_y, 1.2, ui.theme.accent.withAlpha(0.45 * card_alpha * door_open));
            ui.dl.line(dx + dw - ui.theme.px(14), dy + dh - ui.theme.px(4), mid_x + ui.theme.px(12), horizon_y, 1.2, ui.theme.accent.withAlpha(0.45 * card_alpha * door_open));
            ui.dl.circle(mid_x, horizon_y, ui.theme.px(4.0), ui.theme.accent.withAlpha(0.80 * card_alpha * door_open), m.Vec4{}, 0);

            // Left & right blast door leaves sliding outward
            const inset = ui.theme.px(3);
            const max_leaf_w = (dw - inset * 2.0) * 0.5;
            const leaf_w = @max(max_leaf_w * (1.0 - door_open * 0.82), ui.theme.px(8));
            const leaf_col = m.Vec4.init(0.24, 0.26, 0.30, 0.98 * card_alpha);
            const leaf_bdr = ui.theme.accent.withAlpha(0.70 * card_alpha);

            ui.dl.roundedRect(
                .{ .x = dx + inset, .y = dy + inset, .w = leaf_w, .h = dh - inset * 2.0 },
                leaf_col,
                ui.theme.px(4),
                leaf_bdr,
                1.0,
                0,
            );
            ui.dl.roundedRect(
                .{ .x = dx + dw - inset - leaf_w, .y = dy + inset, .w = leaf_w, .h = dh - inset * 2.0 },
                leaf_col,
                ui.theme.px(4),
                leaf_bdr,
                1.0,
                0,
            );

            // Title & Route Subtitle
            const title_r = Rect{ .x = card.x + ui.theme.px(18), .y = dy + dh + ui.theme.px(10), .w = card.w - ui.theme.px(36), .h = ui.theme.px(20) };
            ui.dl.textInRect(atlas, title_r, ui.theme.px(12.5), self.title, ui.theme.accent.withAlpha(card_alpha), .center);

            const sub_r = Rect{ .x = card.x + ui.theme.px(18), .y = title_r.y + ui.theme.px(22), .w = card.w - ui.theme.px(36), .h = ui.theme.px(18) };
            ui.dl.textInRect(atlas, sub_r, ui.theme.px(11.2), self.subtitle, ui.theme.text.withAlpha(card_alpha), .center);

            // Segmented retro progress bar
            const segs: usize = 16;
            const bar_w = card.w - ui.theme.px(56);
            const bar_x = card.x + ui.theme.px(28);
            const bar_y = sub_r.y + ui.theme.px(26);
            const gap = ui.theme.px(3);
            const seg_w = (bar_w - gap * @as(f32, @floatFromInt(segs - 1))) / @as(f32, @floatFromInt(segs));
            for (0..segs) |si| {
                const sf = (@as(f32, @floatFromInt(si)) + 0.5) / @as(f32, @floatFromInt(segs));
                const lit = prog >= sf;
                const scol = if (lit)
                    ui.theme.accent.withAlpha(0.95 * card_alpha)
                else
                    ui.theme.control_bg.withAlpha(0.65 * card_alpha);
                ui.dl.roundedRect(
                    .{
                        .x = bar_x + @as(f32, @floatFromInt(si)) * (seg_w + gap),
                        .y = bar_y,
                        .w = seg_w,
                        .h = ui.theme.px(8),
                    },
                    scol,
                    ui.theme.px(2),
                    m.Vec4{},
                    0,
                    0,
                );
            }

            // Status readout line
            var status_buf: [160]u8 = undefined;
            const status_s = switch (self.phase) {
                .cutscene_out => "PAUSING SCENE • SEALING BULKHEAD…",
                .loading => std.fmt.bufPrint(&status_buf, "LOADING {s}…", .{self.target_basename}) catch "LOADING SCENE…",
                .cutscene_in => if (self.cache_hit)
                    (std.fmt.bufPrint(&status_buf, "LOADED {s} (CACHE HIT • {d} CACHED)", .{ self.target_basename, self.cached_count }) catch "ENTERING…")
                else
                    (std.fmt.bufPrint(&status_buf, "LOADED {s} (VRAM SWAPPED • {d} CACHED)", .{ self.target_basename, self.cached_count }) catch "ENTERING…"),
            };
            const st_r = Rect{ .x = card.x + ui.theme.px(18), .y = bar_y + ui.theme.px(16), .w = card.w - ui.theme.px(36), .h = ui.theme.px(18) };
            ui.dl.textInRect(atlas, st_r, ui.theme.px(10.2), status_s, ui.theme.text_muted.withAlpha(card_alpha), .center);
        }
    }
};

test "floating control projects into screen space and detects hover" {
    var cam = Camera{};
    cam.setFromSpec(.{
        .mode = .seated,
        .seat_eye = m.Vec3.init(0.0, 1.25, 1.24),
        .yaw_deg = 180.0, // Facing +Z rear airlock door
        .pitch_deg = 0.0,
        .fov_deg = 58.0,
    }, true);

    const ctrls = [_]model.ControlDef{
        .{
            .name = "office_exit",
            .label = "Deck B Corridor",
            .prompt = "Exit to Corridor",
            .pos = m.Vec3.init(-0.42, 1.34, 2.48),
            .normal = m.Vec3.init(0, 0, -1),
            .max_distance = 5.5,
            .target_scene = "corridor.dfs",
            .target_spawn = "from_office",
        },
    };

    const basis = cam.basis();
    const proj = projectControl(&ctrls[0], 0, basis, 1280, 800, 1.0, -100, -100) orelse return error.TestUnexpectedResult;
    try std.testing.expect(!proj.hovered);
    try std.testing.expect(proj.anchor_x > 640.0 and proj.anchor_x < 1200.0);
    try std.testing.expect(proj.anchor_y > 200.0 and proj.anchor_y < 500.0);

    // Hovering over projected anchor hits control 0
    const hit = findHoveredControl(&ctrls, basis, 1280, 800, 1.0, proj.anchor_x, proj.anchor_y);
    try std.testing.expectEqual(@as(?usize, 0), hit);

    // Looking away toward desk (yaw = 0) hides rear door control
    cam.setFromSpec(.{
        .mode = .seated,
        .seat_eye = m.Vec3.init(0.0, 1.25, 1.24),
        .yaw_deg = 0.0,
        .pitch_deg = -7.5,
        .fov_deg = 58.0,
    }, true);
    try std.testing.expect(findHoveredControl(&ctrls, cam.basis(), 1280, 800, 1.0, proj.anchor_x, proj.anchor_y) == null);
}

test "scene transition steps through cutscene_out, loading, and cutscene_in" {
    const gpa = std.testing.allocator;
    var cam = Camera{};
    cam.setFromSpec(.{
        .mode = .seated,
        .seat_eye = m.Vec3.init(0, 1.25, 1.24),
        .yaw_deg = 180.0,
        .pitch_deg = 0.0,
    }, true);

    const ctrl = model.ControlDef{
        .label = "Corridor",
        .prompt = "Exit to Corridor",
        .pos = m.Vec3.init(-0.42, 1.34, 2.48),
        .normal = m.Vec3.init(0, 0, -1),
        .target_scene = "corridor.dfs",
        .target_spawn = "from_office",
    };

    var tr = try SceneTransition.start(gpa, &ctrl, "workspaces/corridor.dfs", cam.cur_pose, "Bay 04");
    defer tr.deinit();

    var sb: f32 = 1.0;
    // Advance past cutscene_out
    try std.testing.expectEqual(StepOutcome.keep_playing, tr.step(0.35, &cam, &sb));
    try std.testing.expectEqual(TransitionPhase.cutscene_out, tr.phase);
    try std.testing.expectEqual(StepOutcome.keep_playing, tr.step(0.35, &cam, &sb));
    try std.testing.expectEqual(TransitionPhase.loading, tr.phase);

    // Must render at least one loading frame before ready_to_load fires
    try std.testing.expectEqual(StepOutcome.keep_playing, tr.step(0.05, &cam, &sb));
    tr.markLoadingFrameRendered();
    try std.testing.expectEqual(StepOutcome.ready_to_load, tr.step(0.05, &cam, &sb));

    // Simulate destination scene arrival
    var dest = model.Scene{
        .arena = std.heap.ArenaAllocator.init(gpa),
        .camera = .{ .mode = .walk, .seat_eye = m.Vec3.init(0.4, 1.56, 3.6), .yaw_deg = 24.0 },
    };
    defer dest.deinit();
    tr.onSceneLoaded(&dest, &cam, false, 1);

    try std.testing.expectEqual(StepOutcome.keep_playing, tr.step(0.45, &cam, &sb));
    try std.testing.expectEqual(TransitionPhase.cutscene_in, tr.phase);
    try std.testing.expectEqual(StepOutcome.finished, tr.step(0.60, &cam, &sb));
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), sb, 1e-4);
}

const std = @import("std");
const m = @import("math.zig");
const cam_mod = @import("camera.zig");
const Camera = cam_mod.Camera;
const model = @import("scene/model.zig");
const state_mod = @import("scene/state.zig");
pub const StateStore = state_mod.StateStore;
const UiCtx = @import("ui/core.zig").UiCtx;
const Rect = @import("ui/draw.zig").Rect;
const FontAtlas = @import("ui/font.zig").FontAtlas;

pub const ControlEffect = union(enum) {
    none: void,
    begin_transition: usize,
    /// Summon the add-on link named by `controls[idx].addon` (load stage + stitch, no scene change).
    summon_link: usize,
    open_computer: struct {
        comp_idx: usize,
        toast: []const u8 = "",
    },
    activated_tech: struct {
        toast: []const u8 = "",
        look_at_ctrl_idx: ?usize = null,
        state_changed: bool = false,
        toggled_on: bool = false,
    },
};

pub const ComputerActionEffect = struct {
    toast: []const u8 = "",
    close_modal: bool = false,
    look_at_ctrl_idx: ?usize = null,
    state_changed: bool = false,
};

pub const GuideHudResult = struct {
    toggle_collapsed: bool = false,
    look_at_ctrl_idx: ?usize = null,
    open_comp_idx: ?usize = null,
};

pub const ComputerModalResult = struct {
    close: bool = false,
    triggered_action_idx: ?usize = null,
};

/// Returns the index of the first incomplete step in `protocol`, or `null` when all steps are done.
pub fn activeProtocolStepIdx(protocol: *const model.ProtocolSpec, state: *const StateStore) ?usize {
    for (protocol.steps, 0..) |*step, idx| {
        if (step.done_when.len > 0 and !state.isSatisfied(step.done_when)) {
            return idx;
        }
    }
    return null;
}

/// Returns the control index currently highlighted by the room's active protocol step (or done target).
pub fn activeProtocolControlIdx(scene: *const model.Scene, state: *const StateStore) ?usize {
    const pr = &(scene.protocol orelse return null);
    if (activeProtocolStepIdx(pr, state)) |sidx| {
        return scene.findControlIdx(pr.steps[sidx].target_control);
    }
    return scene.findControlIdx(pr.done_target_control);
}

/// Smoothly orient the camera toward a 3D world point without resetting walked floor position.
pub fn lookAtWorldPoint(camera: *Camera, target_pos: m.Vec3) void {
    if (camera.active_mode == .orbit) {
        camera.active_mode = camera.primaryGroundedMode();
    }
    if (camera.active_mode.isGrounded()) {
        const anchor = camera.seated_ctrl.seat_anchor.add(camera.seated_ctrl.scoot_offset);
        const rel = target_pos.sub(anchor);
        const dist = @max(rel.len(), 0.05);
        const dir = rel.scale(1.0 / dist);
        camera.seated_ctrl.yaw = std.math.atan2(-dir.x, -dir.z);
        camera.seated_ctrl.pitch = m.clamp(std.math.asin(m.clamp(dir.y, -0.98, 0.98)), -0.80, 0.72);
        camera.seated_ctrl.lean = 0.06;
        camera.goal_pose = camera.seated_ctrl.currentPose();
    } else if (camera.active_mode == .fly) {
        const rel = target_pos.sub(camera.fly_ctrl.pos);
        const dist = @max(rel.len(), 0.05);
        const dir = rel.scale(1.0 / dist);
        camera.fly_ctrl.yaw = std.math.atan2(-dir.x, -dir.z);
        camera.fly_ctrl.pitch = m.clamp(std.math.asin(m.clamp(dir.y, -0.98, 0.98)), -1.2, 1.2);
    }
}

/// Resolve dynamic state overrides for a computer terminal's theme, title, and status lines.
pub fn resolveComputerDisplay(
    comp: *const model.ComputerDef,
    state: *const StateStore,
) struct {
    theme: model.ScreenTheme,
    title: []const u8,
    lines: []const []const u8,
} {
    var theme = comp.theme;
    var title = comp.title;
    var lines = comp.lines;
    for (comp.states) |sst| {
        if (state.isSatisfied(sst.when)) {
            if (sst.theme) |th| theme = th;
            if (sst.title) |ttl| title = ttl;
            if (sst.lines) |lns| lines = lns;
        }
    }
    return .{ .theme = theme, .title = title, .lines = lines };
}

/// Resolve the default value for a toggle control (`ctrl.default_value` or matching constant in `scene.vars`).
pub fn resolveControlDefault(scene: *const model.Scene, ctrl: *const model.ControlDef) f32 {
    if (ctrl.default_value) |dv| return dv;
    if (ctrl.toggle_var.len > 0) {
        for (scene.vars) |vd| {
            if (std.mem.eql(u8, vd.name, ctrl.toggle_var)) {
                switch (vd.val) {
                    .constant => |c| return c,
                    else => {},
                }
            }
        }
    }
    return 0.0;
}

/// Seed any unset toggle control defaults into `state` (preserving values already loaded from `save.zon`).
pub fn seedSceneDefaults(scene: *const model.Scene, state: *StateStore) !void {
    for (scene.controls) |*ctrl| {
        if (ctrl.toggle_var.len > 0) {
            try state.seedDefault(ctrl.toggle_var, resolveControlDefault(scene, ctrl));
        }
    }
    for (scene.sims) |sim| {
        if (sim.name.len == 0) continue;
        if (state.lookupTarget(sim.name) == null) {
            try state.setRuntime(sim.name, sim.initial, true);
        }
    }
}

/// Advance the scene's runtime fill/drain integrators (see `model.SimVar`). Values are clamped, so a
/// pump with `max` set below an overflow rim can never go past it.
pub fn stepSimulations(scene: *const model.Scene, state: *StateStore, dt: f32) !void {
    const step = m.clamp(dt, 0.0, 0.25);
    for (scene.sims) |sim| {
        if (sim.name.len == 0) continue;
        const cur = state.getOrDefault(sim.name, sim.initial);
        const active = state.isSatisfied(sim.active_when);
        const delta = (if (active) sim.rate else -sim.decay) * step;
        try state.setRuntime(sim.name, m.clamp(cur + delta, sim.min, sim.max), true);
    }
}

/// Activate a 3D floating control (portal, sealed door, room computer, or direct tactile tech).
pub fn activateControl(
    scene: *const model.Scene,
    ctrl_idx: usize,
    state: *StateStore,
) !ControlEffect {
    if (ctrl_idx >= scene.controls.len) return .none;
    const ctrl = &scene.controls[ctrl_idx];
    const unlocked = state.isSatisfied(ctrl.requires);

    switch (ctrl.kind) {
        .portal => {
            if (!unlocked) {
                if (scene.findComputerIdx(ctrl.locked_computer)) |cidx| {
                    const msg = if (ctrl.locked_hint.len > 0)
                        ctrl.locked_hint
                    else
                        "Bulkhead sealed — follow the terminal protocol to unlock transit";
                    return .{ .open_computer = .{ .comp_idx = cidx, .toast = msg } };
                }
                const hint = if (ctrl.locked_hint.len > 0)
                    ctrl.locked_hint
                else
                    "Door is sealed — complete the room protocol first";
                return .{ .activated_tech = .{
                    .toast = hint,
                    .look_at_ctrl_idx = activeProtocolControlIdx(scene, state),
                } };
            }
            if (ctrl.target_scene.len > 0) {
                return .{ .begin_transition = ctrl_idx };
            }
            return .none;
        },
        .computer => {
            if (!unlocked) {
                const hint = if (ctrl.locked_hint.len > 0) ctrl.locked_hint else "Station offline — check prerequisite systems";
                return .{ .activated_tech = .{
                    .toast = hint,
                    .look_at_ctrl_idx = activeProtocolControlIdx(scene, state),
                } };
            }
            if (scene.findComputerIdx(ctrl.target_computer)) |cidx| {
                return .{ .open_computer = .{ .comp_idx = cidx, .toast = ctrl.toast } };
            }
            return .none;
        },
        .summon => {
            if (!unlocked) {
                const hint = if (ctrl.locked_hint.len > 0) ctrl.locked_hint else "Not available yet — complete the room protocol first";
                return .{ .activated_tech = .{
                    .toast = hint,
                    .look_at_ctrl_idx = activeProtocolControlIdx(scene, state),
                } };
            }
            if (ctrl.toggle_var.len > 0 and ctrl.addon.len > 0) {
                var ready_buf: [96]u8 = undefined;
                const ready_key = std.fmt.bufPrint(&ready_buf, "{s}_ready", .{ctrl.addon}) catch "";
                if (state.get(ready_key) >= 0.5) {
                    const v = try state.toggleWithDefault(ctrl.toggle_var, 0.0);
                    if (ctrl.runtime) state.markEphemeral(ctrl.toggle_var);
                    const msg = if (v >= 0.5)
                        (if (ctrl.toast_on.len > 0) ctrl.toast_on else "Door closed")
                    else
                        (if (ctrl.toast_off.len > 0) ctrl.toast_off else "Door opened");
                    return .{ .activated_tech = .{
                        .toast = msg,
                        .state_changed = true,
                        .toggled_on = (v >= 0.5),
                    } };
                }
            }
            // A summon control may also set a var first (e.g. "open the door": cabin_door_closed = 0).
            if (ctrl.set_var.len > 0) {
                try state.set(ctrl.set_var, ctrl.set_value);
                if (ctrl.runtime) state.markEphemeral(ctrl.set_var);
            }
            if (ctrl.addon.len > 0) return .{ .summon_link = ctrl_idx };
            return .none;
        },
        .action => {
            if (!unlocked) {
                const hint = if (ctrl.locked_hint.len > 0) ctrl.locked_hint else "Prerequisite step required before operating this control";
                return .{ .activated_tech = .{
                    .toast = hint,
                    .look_at_ctrl_idx = activeProtocolControlIdx(scene, state),
                } };
            }
            if (ctrl.toggle_var.len > 0) {
                const def_val = resolveControlDefault(scene, ctrl);
                const v = try state.toggleWithDefault(ctrl.toggle_var, def_val);
                if (ctrl.runtime) state.markEphemeral(ctrl.toggle_var);
                const msg = if (v >= 0.5 and ctrl.toast_on.len > 0)
                    ctrl.toast_on
                else if (v < 0.5 and ctrl.toast_off.len > 0)
                    ctrl.toast_off
                else if (ctrl.toast.len > 0)
                    ctrl.toast
                else if (v >= 0.5)
                    "System engaged"
                else
                    "System set to standby";
                return .{ .activated_tech = .{
                    .toast = msg,
                    .state_changed = true,
                    .toggled_on = (v >= 0.5),
                } };
            }
            if (ctrl.set_var.len > 0) {
                try state.set(ctrl.set_var, ctrl.set_value);
                if (ctrl.runtime) state.markEphemeral(ctrl.set_var);
                const msg = if (ctrl.toast.len > 0) ctrl.toast else "Control activated";
                return .{ .activated_tech = .{
                    .toast = msg,
                    .state_changed = true,
                    .toggled_on = (ctrl.set_value >= 0.5),
                } };
            }
            return .{ .activated_tech = .{ .toast = ctrl.toast } };
        },
    }
}

/// Execute an action inside an interactive room computer terminal.
pub fn executeComputerAction(
    scene: *const model.Scene,
    comp_idx: usize,
    act_idx: usize,
    state: *StateStore,
) !ComputerActionEffect {
    if (comp_idx >= scene.computers.len) return .{};
    const comp = &scene.computers[comp_idx];
    if (act_idx >= comp.actions.len) return .{};
    const act = &comp.actions[act_idx];

    if (!state.isSatisfied(act.requires)) {
        const msg = if (act.blocked_msg.len > 0)
            act.blocked_msg
        else
            "Complete the highlighted room protocol step first";
        return .{
            .toast = msg,
            .close_modal = false,
            .look_at_ctrl_idx = activeProtocolControlIdx(scene, state),
        };
    }

    var changed = false;
    if (act.toggle_var.len > 0) {
        _ = try state.toggle(act.toggle_var);
        changed = true;
    } else if (act.set_var.len > 0) {
        try state.set(act.set_var, act.set_value);
        changed = true;
    }

    const look_idx: ?usize = if (std.mem.eql(u8, act.look_at_control, "next_protocol"))
        activeProtocolControlIdx(scene, state)
    else
        scene.findControlIdx(act.look_at_control);

    return .{
        .toast = act.toast,
        .close_modal = act.close_on_exec,
        .look_at_ctrl_idx = look_idx,
        .state_changed = changed,
    };
}

/// Measure or draw word-wrapped text cleanly inside `max_w`, returning total vertical height used.
pub fn drawWrappedText(
    ui: ?*UiCtx,
    atlas: *const FontAtlas,
    x: f32,
    y_start: f32,
    max_w: f32,
    font_px: f32,
    line_h: f32,
    str: []const u8,
    color: m.Vec4,
) f32 {
    if (str.len == 0) return 0;
    var y = y_start;
    var line_buf: [256]u8 = undefined;
    var line_len: usize = 0;

    var words = std.mem.tokenizeAny(u8, str, " \t\r\n");
    while (words.next()) |word| {
        const needed = if (line_len == 0) word.len else line_len + 1 + word.len;
        if (needed < line_buf.len) {
            if (line_len == 0) {
                @memcpy(line_buf[0..word.len], word);
                line_len = word.len;
                continue;
            }
            line_buf[line_len] = ' ';
            @memcpy(line_buf[line_len + 1 .. needed], word);
            const w = atlas.measureWidth(line_buf[0..needed], font_px);
            if (w <= max_w) {
                line_len = needed;
                continue;
            }
        }
        // Flush current line
        if (line_len > 0) {
            if (ui) |u| u.dl.text(atlas, x, y, font_px, line_buf[0..line_len], color);
            y += line_h;
            line_len = 0;
        }
        const copy_n = @min(word.len, line_buf.len);
        @memcpy(line_buf[0..copy_n], word[0..copy_n]);
        line_len = copy_n;
    }

    if (line_len > 0) {
        if (ui) |u| u.dl.text(atlas, x, y, font_px, line_buf[0..line_len], color);
        y += line_h;
    }
    return y - y_start;
}

fn computerAccentPalette(theme: model.ScreenTheme) struct {
    accent: m.Vec4,
    accent_dim: m.Vec4,
    crt_bg: m.Vec4,
    crt_fg: m.Vec4,
} {
    return switch (theme) {
        .cyan => .{
            .accent = m.Vec4.init(0.30, 0.86, 0.98, 1.0),
            .accent_dim = m.Vec4.init(0.20, 0.62, 0.76, 1.0),
            .crt_bg = m.Vec4.init(0.025, 0.052, 0.075, 0.98),
            .crt_fg = m.Vec4.init(0.56, 0.94, 1.0, 1.0),
        },
        .green => .{
            .accent = m.Vec4.init(0.32, 0.92, 0.56, 1.0),
            .accent_dim = m.Vec4.init(0.22, 0.68, 0.40, 1.0),
            .crt_bg = m.Vec4.init(0.022, 0.056, 0.034, 0.98),
            .crt_fg = m.Vec4.init(0.52, 0.97, 0.68, 1.0),
        },
        else => .{
            .accent = m.Vec4.init(0.96, 0.68, 0.26, 1.0),
            .accent_dim = m.Vec4.init(0.76, 0.50, 0.18, 1.0),
            .crt_bg = m.Vec4.init(0.055, 0.038, 0.018, 0.98),
            .crt_fg = m.Vec4.init(1.0, 0.80, 0.38, 1.0),
        },
    };
}

/// Draw the top-left live Protocol Checklist & Room Tech Instructions HUD.
pub fn drawGuideHud(
    ui: *UiCtx,
    atlas: *const FontAtlas,
    scene: *const model.Scene,
    state: *const StateStore,
    margin: f32,
    top_y: f32,
    collapsed: bool,
) GuideHudResult {
    var out = GuideHudResult{};

    // Count interactive tech stations (computers, actions, or controls with instructions)
    var tech_indices: [6]usize = undefined;
    var tech_count: usize = 0;
    for (scene.controls, 0..) |*ct, idx| {
        if (ct.kind == .computer or ct.kind == .action or ct.kind == .summon or (ct.instructions.len > 0 and ct.requires.len > 0)) {
            if (tech_count < tech_indices.len) {
                tech_indices[tech_count] = idx;
                tech_count += 1;
            }
        }
    }

    if (scene.protocol == null and tech_count == 0) return out;

    if (collapsed) {
        const pill_r = Rect{
            .x = margin,
            .y = top_y,
            .w = ui.theme.px(204),
            .h = ui.theme.px(30),
        };
        const lbl = if (scene.protocol != null) "Protocol & Tech Guide (G)" else "Room Tech Guide (G)";
        if (ui.button(atlas, "guide_expand_btn", pill_r, lbl, false)) {
            out.toggle_collapsed = true;
        }
        return out;
    }

    const pw = @min(ui.theme.px(344), ui.viewport_w - margin * 2.0);
    const pad = ui.theme.px(12);
    const inner_w = pw - pad * 2.0;
    const f_body = ui.theme.px(10.6);
    const lh_body = ui.theme.px(15.0);

    // Pre-measure exact card height
    var content_h: f32 = ui.theme.px(30); // header row
    if (scene.protocol) |*pr| {
        const active_step = activeProtocolStepIdx(pr, state);
        if (active_step != null and pr.summary.len > 0) {
            content_h += drawWrappedText(null, atlas, 0, 0, inner_w, f_body, lh_body, pr.summary, m.Vec4{}) + ui.theme.px(6);
        }
        for (pr.steps, 0..) |*step, sidx| {
            if (active_step != null and active_step.? == sidx) {
                const inst_h = drawWrappedText(null, atlas, 0, 0, inner_w - ui.theme.px(16), f_body, lh_body, step.instruction, m.Vec4{});
                const has_loc = scene.findControlIdx(step.target_control) != null;
                content_h += ui.theme.px(26) + inst_h + (if (has_loc) ui.theme.px(30) else ui.theme.px(8)) + ui.theme.px(6);
            } else {
                content_h += ui.theme.px(20);
            }
        }
        if (active_step == null) {
            const done_h = drawWrappedText(null, atlas, 0, 0, inner_w - ui.theme.px(16), f_body, lh_body, pr.done_summary, m.Vec4{});
            const has_done_loc = scene.findControlIdx(pr.done_target_control) != null;
            content_h += ui.theme.px(26) + done_h + (if (has_done_loc) ui.theme.px(30) else ui.theme.px(8));
        }
    } else {
        content_h += ui.theme.px(18); // subtitle hint
        for (tech_indices[0..tech_count]) |cidx| {
            const ct = &scene.controls[cidx];
            const ih = if (ct.instructions.len > 0)
                drawWrappedText(null, atlas, 0, 0, inner_w - ui.theme.px(12), ui.theme.px(10.2), ui.theme.px(14.0), ct.instructions, m.Vec4{})
            else
                0;
            content_h += ui.theme.px(26) + ih + ui.theme.px(6);
        }
    }

    const panel_r = Rect{
        .x = margin,
        .y = top_y,
        .w = pw,
        .h = content_h + pad * 1.5,
    };
    ui.panel(panel_r, ui.theme.px(12), true);

    var y = panel_r.y + ui.theme.px(10);
    const x = panel_r.x + pad;

    const hdr_title = if (scene.protocol) |*pr| pr.title else "ROOM TECH // SIMPLE GUIDE";
    ui.dl.text(atlas, x, y + ui.theme.px(2), ui.theme.px(11.4), hdr_title, ui.theme.accent);

    const hide_r = Rect{
        .x = panel_r.x + pw - pad - ui.theme.px(48),
        .y = y - ui.theme.px(2),
        .w = ui.theme.px(48),
        .h = ui.theme.px(22),
    };
    if (ui.button(atlas, "guide_hide_btn", hide_r, "Hide (G)", false)) {
        out.toggle_collapsed = true;
    }
    y += ui.theme.px(26);

    if (scene.protocol) |*pr| {
        const active_step = activeProtocolStepIdx(pr, state);
        if (active_step != null and pr.summary.len > 0) {
            y += drawWrappedText(ui, atlas, x, y, inner_w, f_body, lh_body, pr.summary, ui.theme.text_muted) + ui.theme.px(6);
        }

        const green = m.Vec4.init(0.32, 0.90, 0.54, 1.0);
        for (pr.steps, 0..) |*step, sidx| {
            const is_done = step.done_when.len > 0 and state.isSatisfied(step.done_when);
            const is_cur = (active_step != null and active_step.? == sidx);

            if (is_cur) {
                const inst_h = drawWrappedText(null, atlas, 0, 0, inner_w - ui.theme.px(16), f_body, lh_body, step.instruction, m.Vec4{});
                const loc_cidx = scene.findControlIdx(step.target_control);
                const box_h = ui.theme.px(26) + inst_h + (if (loc_cidx != null) ui.theme.px(30) else ui.theme.px(8));
                const step_r = Rect{ .x = x, .y = y, .w = inner_w, .h = box_h };
                ui.dl.roundedRect(
                    step_r,
                    m.Vec4.init(0.16, 0.14, 0.10, 0.92),
                    ui.theme.px(8),
                    ui.theme.accent.withAlpha(0.75),
                    1.2,
                    0,
                );

                var st_buf: [128]u8 = undefined;
                const st_lbl = std.fmt.bufPrint(&st_buf, "STEP {d}  •  {s}", .{ sidx + 1, step.title }) catch step.title;
                ui.dl.text(atlas, x + ui.theme.px(8), y + ui.theme.px(6), ui.theme.px(11.0), st_lbl, ui.theme.accent);

                var sy = y + ui.theme.px(23);
                sy += drawWrappedText(ui, atlas, x + ui.theme.px(8), sy, inner_w - ui.theme.px(16), f_body, lh_body, step.instruction, ui.theme.text);

                if (loc_cidx) |cidx| {
                    var bid_buf: [32]u8 = undefined;
                    const bid = std.fmt.bufPrint(&bid_buf, "proto_loc_{d}", .{sidx}) catch "proto_loc";
                    const btn_r = Rect{
                        .x = x + ui.theme.px(8),
                        .y = sy + ui.theme.px(4),
                        .w = inner_w - ui.theme.px(16),
                        .h = ui.theme.px(22),
                    };
                    if (ui.button(atlas, bid, btn_r, "Locate Tech Station  >>", false)) {
                        out.look_at_ctrl_idx = cidx;
                    }
                }
                y += box_h + ui.theme.px(6);
            } else {
                const dot_col = if (is_done) green else ui.theme.text_muted.withAlpha(0.45);
                ui.dl.circle(x + ui.theme.px(6), y + ui.theme.px(8), ui.theme.px(3.5), dot_col, m.Vec4{}, 0);
                var row_buf: [128]u8 = undefined;
                const row_s = if (is_done)
                    std.fmt.bufPrint(&row_buf, "{d}. {s}  [DONE]", .{ sidx + 1, step.title }) catch step.title
                else
                    std.fmt.bufPrint(&row_buf, "{d}. {s}", .{ sidx + 1, step.title }) catch step.title;
                const txt_col = if (is_done) green.withAlpha(0.95) else ui.theme.text_muted;
                ui.dl.text(atlas, x + ui.theme.px(16), y + ui.theme.px(1), ui.theme.px(10.6), row_s, txt_col);
                y += ui.theme.px(20);
            }
        }

        if (active_step == null) {
            const done_h = drawWrappedText(null, atlas, 0, 0, inner_w - ui.theme.px(16), f_body, lh_body, pr.done_summary, m.Vec4{});
            const done_cidx = scene.findControlIdx(pr.done_target_control);
            const box_h = ui.theme.px(26) + done_h + (if (done_cidx != null) ui.theme.px(30) else ui.theme.px(8));
            const box_r = Rect{ .x = x, .y = y, .w = inner_w, .h = box_h };
            ui.dl.roundedRect(
                box_r,
                m.Vec4.init(0.08, 0.16, 0.12, 0.92),
                ui.theme.px(8),
                green.withAlpha(0.80),
                1.2,
                0,
            );
            ui.dl.text(atlas, x + ui.theme.px(8), y + ui.theme.px(6), ui.theme.px(11.0), "PROTOCOL COMPLETE  •  CLEAR FOR TRANSIT", green);
            var dy = y + ui.theme.px(23);
            dy += drawWrappedText(ui, atlas, x + ui.theme.px(8), dy, inner_w - ui.theme.px(16), f_body, lh_body, pr.done_summary, ui.theme.text);
            if (done_cidx) |cidx| {
                const btn_r = Rect{
                    .x = x + ui.theme.px(8),
                    .y = dy + ui.theme.px(4),
                    .w = inner_w - ui.theme.px(16),
                    .h = ui.theme.px(22),
                };
                if (ui.button(atlas, "proto_done_loc", btn_r, "Face Unsealed Blast Gate  >>", true)) {
                    out.look_at_ctrl_idx = cidx;
                }
            }
        }
    } else {
        ui.dl.text(atlas, x, y, ui.theme.px(10.3), "Hover any station + press Space or Click to operate:", ui.theme.text_muted);
        y += ui.theme.px(18);

        for (tech_indices[0..tech_count], 0..) |cidx, ti| {
            const ct = &scene.controls[cidx];
            const ih = if (ct.instructions.len > 0)
                drawWrappedText(null, atlas, 0, 0, inner_w - ui.theme.px(12), ui.theme.px(10.2), ui.theme.px(14.0), ct.instructions, m.Vec4{})
            else
                0;
            const item_h = ui.theme.px(26) + ih;
            const item_r = Rect{ .x = x, .y = y, .w = inner_w, .h = item_h };
            ui.dl.roundedRect(item_r, m.Vec4.init(0.13, 0.14, 0.17, 0.85), ui.theme.px(7), ui.theme.border, 1.0, 0);

            const tag_col = if (ct.kind == .computer)
                m.Vec4.init(0.34, 0.86, 0.98, 1.0)
            else
                ui.theme.accent;
            ui.dl.text(atlas, x + ui.theme.px(7), y + ui.theme.px(5), ui.theme.px(10.8), ct.label, tag_col);

            var lid_buf: [24]u8 = undefined;
            const lid = std.fmt.bufPrint(&lid_buf, "tech_look_{d}", .{ti}) catch "tech_look";
            const look_r = Rect{
                .x = x + inner_w - ui.theme.px(52),
                .y = y + ui.theme.px(3),
                .w = ui.theme.px(48),
                .h = ui.theme.px(20),
            };
            if (ui.button(atlas, lid, look_r, "Look", false)) {
                out.look_at_ctrl_idx = cidx;
            }

            if (ct.instructions.len > 0) {
                _ = drawWrappedText(
                    ui,
                    atlas,
                    x + ui.theme.px(7),
                    y + ui.theme.px(23),
                    inner_w - ui.theme.px(12),
                    ui.theme.px(10.2),
                    ui.theme.px(14.0),
                    ct.instructions,
                    ui.theme.text_muted,
                );
            }
            y += item_h + ui.theme.px(6);
        }
    }

    return out;
}

/// Draw the interactive retro-futuristic Room Computer Terminal overlay.
pub fn drawComputerModal(
    ui: *UiCtx,
    atlas: *const FontAtlas,
    comp: *const model.ComputerDef,
    state: *const StateStore,
    anim_time: f32,
) ComputerModalResult {
    var out = ComputerModalResult{};
    const vw = ui.viewport_w;
    const vh = ui.viewport_h;

    // Dim backdrop so CRT readout pops cleanly; clicking outside closes terminal
    const full_r = Rect{ .x = 0, .y = 0, .w = vw, .h = vh };
    ui.registerSurface(full_r);
    ui.dl.roundedRect(full_r, m.Vec4.init(0.02, 0.025, 0.035, 0.62), 0, m.Vec4{}, 0, 0);

    const disp = resolveComputerDisplay(comp, state);
    const pal = computerAccentPalette(disp.theme);

    const two_col = comp.actions.len > 4;
    const mw = @min(ui.theme.px(if (two_col) 860 else 644), vw - ui.theme.px(36));
    const pad = ui.theme.px(18);
    const inner_w = mw - pad * 2.0;

    const guide_h = if (comp.usage_guide.len > 0)
        drawWrappedText(null, atlas, 0, 0, inner_w - ui.theme.px(20), ui.theme.px(10.8), ui.theme.px(15.5), comp.usage_guide, m.Vec4{}) + ui.theme.px(32)
    else
        ui.theme.px(26);

    const n_lines = @max(disp.lines.len, 1);
    const crt_h = ui.theme.px(30) + @as(f32, @floatFromInt(n_lines)) * ui.theme.px(18.5);
    const act_row_h = ui.theme.px(if (two_col) 48 else 50);
    const act_rows = if (two_col) (comp.actions.len + 1) / 2 else comp.actions.len;
    const actions_h = if (comp.actions.len > 0)
        ui.theme.px(22) + @as(f32, @floatFromInt(act_rows)) * (act_row_h + ui.theme.px(7))
    else
        0;

    const mh = ui.theme.px(52) + guide_h + ui.theme.px(12) + crt_h + ui.theme.px(14) + actions_h + pad;
    const mr = Rect{
        .x = (vw - mw) * 0.5,
        .y = @max((vh - mh) * 0.5, ui.theme.px(16)),
        .w = mw,
        .h = mh,
    };

    // Click outside modal card closes cleanly
    if (ui.input.mouse_pressed and !mr.contains(ui.input.mouse_x, ui.input.mouse_y)) {
        out.close = true;
    }

    ui.dl.roundedRect(
        mr,
        m.Vec4.init(0.095, 0.105, 0.125, 0.98),
        ui.theme.px(14),
        pal.accent.withAlpha(0.75),
        1.6,
        26.0,
    );

    var y = mr.y + ui.theme.px(15);
    const x = mr.x + pad;

    // 1. Terminal Header + Close button
    const blink = 0.55 + 0.45 * @sin(anim_time * 4.2);
    ui.dl.circle(x + ui.theme.px(6), y + ui.theme.px(9), ui.theme.px(4.5), pal.accent.withAlpha(blink), m.Vec4{}, 0);
    ui.dl.text(atlas, x + ui.theme.px(18), y, ui.theme.px(13.0), disp.title, pal.accent);
    if (comp.subtitle.len > 0) {
        ui.dl.text(atlas, x + ui.theme.px(18), y + ui.theme.px(17), ui.theme.px(10.2), comp.subtitle, ui.theme.text_muted);
    }

    const close_r = Rect{
        .x = mr.x + mw - pad - ui.theme.px(88),
        .y = y - ui.theme.px(2),
        .w = ui.theme.px(88),
        .h = ui.theme.px(28),
    };
    if (ui.button(atlas, "comp_close_btn", close_r, "Close (Esc)", false)) {
        out.close = true;
    }
    y += ui.theme.px(36);

    // 2. Simple Operator Tech Instructions Box
    const guide_r = Rect{ .x = x, .y = y, .w = inner_w, .h = guide_h };
    ui.dl.roundedRect(
        guide_r,
        m.Vec4.init(0.13, 0.145, 0.175, 0.94),
        ui.theme.px(9),
        pal.accent.withAlpha(0.32),
        1.0,
        0,
    );
    var gy = y + ui.theme.px(7);
    if (comp.usage_guide.len > 0) {
        gy += drawWrappedText(
            ui,
            atlas,
            x + ui.theme.px(10),
            gy,
            inner_w - ui.theme.px(20),
            ui.theme.px(10.8),
            ui.theme.px(15.5),
            comp.usage_guide,
            ui.theme.text,
        ) + ui.theme.px(3);
    }
    var hint_buf: [96]u8 = undefined;
    const hint_s = if (comp.actions.len > 0)
        std.fmt.bufPrint(&hint_buf, "HOW TO OPERATE: Click a command below or press number keys [1]-[{d}]  •  [Esc] Step away", .{@min(comp.actions.len, 9)}) catch
            "HOW TO OPERATE: Click a command below or press number keys [1]-[9]  •  [Esc] Step away"
    else
        "HOW TO OPERATE: Live telemetry readout  •  Press [Esc] or Close to step away";
    ui.dl.text(atlas, x + ui.theme.px(10), gy, ui.theme.px(9.8), hint_s, pal.accent.withAlpha(0.92));
    y += guide_h + ui.theme.px(12);

    // 3. Inset CRT Phosphor Screen Readout
    const crt_r = Rect{ .x = x, .y = y, .w = inner_w, .h = crt_h };
    ui.dl.roundedRect(crt_r, pal.crt_bg, ui.theme.px(10), pal.accent.withAlpha(0.45), 1.2, 0);
    ui.dl.line(
        x + ui.theme.px(10),
        y + ui.theme.px(22),
        x + inner_w - ui.theme.px(10),
        y + ui.theme.px(22),
        1.0,
        pal.accent.withAlpha(0.26),
    );
    ui.dl.text(atlas, x + ui.theme.px(12), y + ui.theme.px(5), ui.theme.px(9.8), "LIVE TELEMETRY // SYSTEM BUS", pal.accent_dim);

    var ly = y + ui.theme.px(27);
    for (disp.lines) |ln| {
        const is_prompt = std.mem.startsWith(u8, ln, ">");
        const lcol = if (is_prompt) pal.accent else pal.crt_fg;
        ui.dl.text(atlas, x + ui.theme.px(14), ly, ui.theme.px(11.4), ln, lcol);
        ly += ui.theme.px(18.5);
    }
    y += crt_h + ui.theme.px(14);

    // 4. Interactive Command Key-Cards
    if (comp.actions.len > 0) {
        ui.dl.text(atlas, x, y, ui.theme.px(10.4), "AVAILABLE COMMANDS", ui.theme.text_muted);
        y += ui.theme.px(19);

        const green = m.Vec4.init(0.30, 0.90, 0.54, 1.0);
        const amber_warn = m.Vec4.init(0.96, 0.64, 0.24, 1.0);
        const col_gap = ui.theme.px(10);
        const card_w = if (two_col) (inner_w - col_gap) * 0.5 else inner_w;
        const grid_top_y = y;

        for (comp.actions, 0..) |*act, ai| {
            const col_i: usize = if (two_col) ai % 2 else 0;
            const row_i: usize = if (two_col) ai / 2 else ai;
            const ax = x + @as(f32, @floatFromInt(col_i)) * (card_w + col_gap);
            const ay = grid_top_y + @as(f32, @floatFromInt(row_i)) * (act_row_h + ui.theme.px(7));
            const ar = Rect{ .x = ax, .y = ay, .w = card_w, .h = act_row_h };
            var aid_buf: [32]u8 = undefined;
            const aid = std.fmt.bufPrint(&aid_buf, "comp_act_{d}", .{ai}) catch "comp_act";
            const id = @import("ui/core.zig").hashId(aid);
            const hovered = ar.contains(ui.input.mouse_x, ui.input.mouse_y);
            if (hovered) {
                ui.wants_mouse = true;
                ui.hot_id = id;
                if (ui.input.mouse_pressed) ui.active_id = id;
            }
            const clicked = (ui.active_id == id and ui.input.mouse_released and hovered);
            if (clicked) {
                out.triggered_action_idx = ai;
            }

            const prereq_ok = state.isSatisfied(act.requires);
            var job_slot: u8 = 0;
            if (std.mem.startsWith(u8, act.set_var, "qtp_job_pick_")) {
                job_slot = std.fmt.parseInt(u8, act.set_var["qtp_job_pick_".len..], 10) catch 0;
            }
            const is_active_job = job_slot != 0 and @as(u8, @intFromFloat(@round(state.get("qtp_job_active")))) == job_slot;
            const is_done = is_active_job or (act.set_var.len > 0 and act.toggle_var.len == 0 and state.get(act.set_var) >= 0.5);
            const is_toggled_on = (act.toggle_var.len > 0 and state.get(act.toggle_var) >= 0.5);

            const row_bg = if (hovered)
                m.Vec4.init(0.18, 0.20, 0.24, 0.98)
            else if (is_done)
                m.Vec4.init(0.09, 0.16, 0.12, 0.94)
            else
                m.Vec4.init(0.135, 0.145, 0.175, 0.95);

            const row_bdr = if (!prereq_ok)
                amber_warn.withAlpha(if (hovered) 0.85 else 0.42)
            else if (is_done or is_toggled_on)
                green.withAlpha(if (hovered) 0.92 else 0.55)
            else
                pal.accent.withAlpha(if (hovered) 0.95 else 0.45);

            ui.dl.roundedRect(ar, row_bg, ui.theme.px(9), row_bdr, if (hovered) 1.6 else 1.1, 0);

            // Left number keycap [1]..[9]
            const key_r = Rect{
                .x = ar.x + ui.theme.px(8),
                .y = ar.y + ui.theme.px(8),
                .w = ui.theme.px(32),
                .h = ar.h - ui.theme.px(16),
            };
            var k_buf: [12]u8 = undefined;
            const k_lbl = std.fmt.bufPrint(&k_buf, "[{d}]", .{ai + 1}) catch "[*]";
            const key_bg = if (hovered and prereq_ok) pal.accent else ui.theme.control_bg;
            const key_fg = if (hovered and prereq_ok) ui.theme.accent_fg else pal.accent;
            ui.dl.roundedRect(key_r, key_bg, ui.theme.px(6), ui.theme.border, 1.0, 0);
            ui.dl.textInRect(atlas, key_r, ui.theme.px(11.0), k_lbl, key_fg, .center);

            // Right status badge
            const badge_w = ui.theme.px(if (two_col) 64 else 78);
            const badge_r = Rect{
                .x = ar.x + ar.w - badge_w - ui.theme.px(8),
                .y = ar.y + ui.theme.px(11),
                .w = badge_w,
                .h = ar.h - ui.theme.px(22),
            };
            var cd_buf: [16]u8 = undefined;
            const badge_txt: []const u8 = if (!prereq_ok) blk: {
                if (job_slot != 0) {
                    var cd_var_buf: [20]u8 = undefined;
                    const cd_var = std.fmt.bufPrint(&cd_var_buf, "qtp_job_cd_{d}", .{job_slot}) catch "";
                    const rem: u32 = @intFromFloat(@ceil(@max(state.get(cd_var), 0.0)));
                    if (rem > 0) {
                        break :blk std.fmt.bufPrint(&cd_buf, "{d}s", .{rem}) catch "WAIT";
                    }
                }
                break :blk "LOCKED";
            } else if (is_done)
                "ACTIVE"
            else if (act.toggle_var.len > 0)
                (if (is_toggled_on) "ON" else "OFF")
            else if (job_slot != 0)
                "TAKE >>"
            else
                "RUN >>";
            const badge_col = if (!prereq_ok)
                amber_warn
            else if (is_done or is_toggled_on)
                green
            else
                pal.accent;
            ui.dl.roundedRect(badge_r, badge_col.withAlpha(0.16), ui.theme.px(5), badge_col.withAlpha(0.55), 1.0, 0);
            ui.dl.textInRect(atlas, badge_r, ui.theme.px(9.6), badge_txt, badge_col, .center);

            // Center title + simple instruction subtitle (clipped cleanly before status badge)
            const tx = key_r.x + key_r.w + ui.theme.px(9);
            const max_txt_w = @max(badge_r.x - tx - ui.theme.px(8), ui.theme.px(60));
            ui.dl.pushClip(.{ .x = tx, .y = ar.y, .w = max_txt_w, .h = ar.h });
            const main_lbl = if (is_done and act.done_label.len > 0) act.done_label else act.label;
            ui.dl.text(atlas, tx, ar.y + ui.theme.px(7), ui.theme.px(if (two_col) 10.8 else 11.5), main_lbl, ui.theme.text);

            const sub_txt = if (!prereq_ok and act.blocked_msg.len > 0) act.blocked_msg else act.desc;
            const sub_col = if (!prereq_ok) amber_warn.withAlpha(0.95) else ui.theme.text_muted;
            if (sub_txt.len > 0) {
                ui.dl.text(atlas, tx, ar.y + ui.theme.px(25), ui.theme.px(if (two_col) 9.2 else 9.8), sub_txt, sub_col);
            }
            ui.dl.popClip();
        }
        y = grid_top_y + @as(f32, @floatFromInt(act_rows)) * (act_row_h + ui.theme.px(7));
    }

    return out;
}

test "3-step unseal protocol unlocks sealed blast gate via actions and computer commands" {
    const gpa = std.testing.allocator;
    const dfs_parser = @import("scene/dfs_parser.zig");

    const src: [:0]const u8 =
        \\.{
        \\    .space = 1,
        \\    .name = "Bulkhead Protocol Test",
        \\    .protocol = .{
        \\        .title = "SEAL PROTOCOL",
        \\        .done_target_control = .blast_gate,
        \\        .steps = .{
        \\            .{ .title = "Equalize", .done_when = .atmos_ok, .target_control = .manifold },
        \\            .{ .title = "Sync Harmonics", .done_when = .harm_ok, .target_control = .harm_term },
        \\            .{ .title = "Release Locks", .done_when = .gate_open, .target_control = .seal_term },
        \\        },
        \\    },
        \\    .computers = .{
        \\        .harmonics = .{
        \\            .title = "HARMONICS",
        \\            .actions = .{
        \\                .{ .label = "Sync Damper", .set_var = .harm_ok },
        \\            },
        \\        },
        \\        .seal_matrix = .{
        \\            .title = "SEAL MATRIX",
        \\            .actions = .{
        \\                .{ .label = "Unseal", .requires = "atmos_ok & harmonics_ok_alias", .blocked_msg = "Need steps 1 & 2" },
        \\                .{ .label = "Release Blast Gate", .requires = "atmos_ok & harm_ok", .set_var = .gate_open, .close_on_exec = true, .look_at_control = .blast_gate },
        \\            },
        \\        },
        \\    },
        \\    .controls = .{
        \\        .{ .name = "blast_gate", .target_scene = "bridge_spine.dfs", .requires = "gate_open", .locked_computer = .seal_matrix },
        \\        .{ .name = "manifold", .set_var = .atmos_ok },
        \\        .{ .name = "harm_term", .computer = .harmonics },
        \\        .{ .name = "seal_term", .computer = .seal_matrix },
        \\    },
        \\}
    ;

    const parsed = try dfs_parser.parseScene(gpa, src, "proto.dfs");
    var sc = parsed.ok;
    defer sc.deinit();

    var state = StateStore.init(gpa);
    defer state.deinit();

    // Initially step 0 (manifold -> control idx 1) is active, and blast_gate opens seal_matrix computer
    try std.testing.expectEqual(@as(?usize, 0), activeProtocolStepIdx(&sc.protocol.?, &state));
    try std.testing.expectEqual(@as(?usize, 1), activeProtocolControlIdx(&sc, &state));

    const locked_eff = try activateControl(&sc, 0, &state);
    try std.testing.expect(locked_eff == .open_computer);
    try std.testing.expectEqual(@as(usize, 1), locked_eff.open_computer.comp_idx);

    // Trying to release blast gate before steps 1 & 2 fails cleanly and points to step 0 control (idx 1)
    const blocked = try executeComputerAction(&sc, 1, 1, &state);
    try std.testing.expect(!blocked.close_modal);
    try std.testing.expectEqual(@as(?usize, 1), blocked.look_at_ctrl_idx);
    try std.testing.expect(!state.isSatisfied("gate_open"));

    // Step 1: Activate manifold control (idx 1)
    _ = try activateControl(&sc, 1, &state);
    try std.testing.expect(state.isSatisfied("atmos_ok"));
    try std.testing.expectEqual(@as(?usize, 1), activeProtocolStepIdx(&sc.protocol.?, &state));

    // Step 2: Execute harmonics computer action 0
    _ = try executeComputerAction(&sc, 0, 0, &state);
    try std.testing.expect(state.isSatisfied("harm_ok"));
    try std.testing.expectEqual(@as(?usize, 2), activeProtocolStepIdx(&sc.protocol.?, &state));

    // Step 3: Execute seal_matrix computer action 1 -> unseals gate, closes modal, looks at blast_gate (idx 0)!
    const unsealed = try executeComputerAction(&sc, 1, 1, &state);
    try std.testing.expect(unsealed.close_modal);
    try std.testing.expectEqual(@as(?usize, 0), unsealed.look_at_ctrl_idx);
    try std.testing.expect(state.isSatisfied("gate_open"));
    try std.testing.expectEqual(@as(?usize, null), activeProtocolStepIdx(&sc.protocol.?, &state));

    // Step 4: Activating blast_gate (idx 0) now triggers scene transition!
    const transit = try activateControl(&sc, 0, &state);
    try std.testing.expect(transit == .begin_transition);
    try std.testing.expectEqual(@as(usize, 0), transit.begin_transition);
}

test "ready summon door pad closes and reopens its linked doorway" {
    const gpa = std.testing.allocator;
    const dfs_parser = @import("scene/dfs_parser.zig");
    const src: [:0]const u8 =
        \\.{
        \\    .addons = .{
        \\        .{ .name = "room", .scene = "room.dfs", .closed_var = .room_door_closed },
        \\    },
        \\    .controls = .{
        \\        .{ .name = "room_door", .addon = .room, .prompt = "Open Door" },
        \\    },
        \\}
    ;
    const parsed = try dfs_parser.parseScene(gpa, src, "door_control_test.dfs");
    var sc = parsed.ok;
    defer sc.deinit();

    try std.testing.expectEqualStrings("room_door_closed", sc.controls[0].toggle_var);
    try std.testing.expect(sc.controls[0].runtime);

    var state = StateStore.init(gpa);
    defer state.deinit();
    try state.setRuntime("room_ready", 1.0, true);

    const close = try activateControl(&sc, 0, &state);
    try std.testing.expect(close == .activated_tech);
    try std.testing.expect(close.activated_tech.state_changed);
    try std.testing.expect(close.activated_tech.toggled_on);
    try std.testing.expectEqualStrings("Door closed", close.activated_tech.toast);
    try std.testing.expect(state.isSatisfied("room_door_closed"));

    const close_var_is_ephemeral = for (state.entries.items) |entry| {
        if (std.mem.eql(u8, entry.name, "room_door_closed")) break entry.ephemeral;
    } else false;
    try std.testing.expect(close_var_is_ephemeral);

    const open = try activateControl(&sc, 0, &state);
    try std.testing.expect(open == .activated_tech);
    try std.testing.expect(!open.activated_tech.toggled_on);
    try std.testing.expectEqualStrings("Door opened", open.activated_tech.toast);
    try std.testing.expect(!state.isSatisfied("room_door_closed"));

    try state.setRuntime("room_ready", 0.0, true);
    const summon = try activateControl(&sc, 0, &state);
    try std.testing.expect(summon == .summon_link);
}

test "pullchain toggle control starts default_on, toggles off/on with pull impulse, and respects saved state" {
    const gpa = std.testing.allocator;
    const dfs_parser = @import("scene/dfs_parser.zig");
    const save_mod = @import("save.zig");

    const src: [:0]const u8 =
        \\.{
        \\    .space = 1,
        \\    .name = "Cabin Lamp Test",
        \\    .vars = .{ .cabin_desk_lamp = 1.0, .cabin_desk_lamp_pull = 0.0 },
        \\    .controls = .{
        \\        .{
        \\            .name = "desk_lamp_pullchain",
        \\            .toggle_var = .cabin_desk_lamp,
        \\            .default_on = true,
        \\            .label = "Architect Desk Lamp",
        \\            .prompt = "Turn Off Lamp",
        \\            .off_prompt = "Turn On Lamp",
        \\            .hint = "Pull chain",
        \\            .toast_on = "Lamp ON",
        \\            .toast_off = "Lamp OFF",
        \\            .pos = .{ -0.68, 1.15, -0.43 },
        \\            .card_offset = .{ -150.0, 115.0 },
        \\        },
        \\    },
        \\}
    ;

    const parsed = try dfs_parser.parseScene(gpa, src, "lamp.dfs");
    var sc = parsed.ok;
    defer sc.deinit();

    var state = StateStore.init(gpa);
    defer state.deinit();
    try seedSceneDefaults(&sc, &state);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), state.get("cabin_desk_lamp"), 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), state.getSmooth("cabin_desk_lamp"), 1e-5);

    // First Space press pulls chain -> turns lamp OFF
    const eff1 = try activateControl(&sc, 0, &state);
    try std.testing.expect(eff1 == .activated_tech);
    try std.testing.expect(eff1.activated_tech.state_changed);
    try std.testing.expect(!eff1.activated_tech.toggled_on);
    try std.testing.expectEqualStrings("Lamp OFF", eff1.activated_tech.toast);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), state.get("cabin_desk_lamp"), 1e-5);

    // Mid-pull impulse wave > 0 for 3D pullchain tug
    state.step(0.08);
    try std.testing.expect((state.lookupVarOrPull("cabin_desk_lamp_pull") orelse 0.0) > 0.4);

    // Serialize save and reload into fresh StateStore -> stays OFF even after seedSceneDefaults
    const saved_bytes = try save_mod.serializeStateAlloc(gpa, &state);
    defer gpa.free(saved_bytes);
    const saved_z = try gpa.dupeSentinel(u8, saved_bytes, 0);
    defer gpa.free(saved_z);

    var reloaded = StateStore.init(gpa);
    defer reloaded.deinit();
    try save_mod.parseIntoState(gpa, saved_z, &reloaded);
    try seedSceneDefaults(&sc, &reloaded);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), reloaded.get("cabin_desk_lamp"), 1e-5);

    // Pulling chain again turns lamp back ON
    const eff2 = try activateControl(&sc, 0, &reloaded);
    try std.testing.expect(eff2.activated_tech.toggled_on);
    try std.testing.expectEqualStrings("Lamp ON", eff2.activated_tech.toast);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), reloaded.get("cabin_desk_lamp"), 1e-5);
}

test "bridge_spine door to command_bridge requires both pre-check and clearance and links bidirectionally" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const dfs_parser = @import("scene/dfs_parser.zig");

    const spine_src = try std.Io.Dir.cwd().readFileAllocOptions(io, "workspaces/bridge_spine.dfs", gpa, .limited(4 * 1024 * 1024), .of(u8), 0);
    defer gpa.free(spine_src);
    var spine_parsed = try dfs_parser.parseScene(gpa, spine_src, "workspaces/bridge_spine.dfs");
    var spine_sc = switch (spine_parsed) {
        .ok => |s| s,
        .err => |*e| {
            defer e.deinit();
            std.debug.print("bridge_spine.dfs error: {s}\n", .{e.diag.message});
            return error.TestUnexpectedResult;
        },
    };
    defer spine_sc.deinit();

    const bridge_src = try std.Io.Dir.cwd().readFileAllocOptions(io, "workspaces/command_bridge.dfs", gpa, .limited(4 * 1024 * 1024), .of(u8), 0);
    defer gpa.free(bridge_src);
    var bridge_parsed = try dfs_parser.parseScene(gpa, bridge_src, "workspaces/command_bridge.dfs");
    var bridge_sc = switch (bridge_parsed) {
        .ok => |s| s,
        .err => |*e| {
            defer e.deinit();
            std.debug.print("command_bridge.dfs error: {s}\n", .{e.diag.message});
            return error.TestUnexpectedResult;
        },
    };
    defer bridge_sc.deinit();

    try std.testing.expectEqual(@as(usize, 8), bridge_sc.lights.len);
    const door_idx = spine_sc.findControlIdx("enter_command_bridge") orelse return error.TestUnexpectedResult;
    const door_ctrl = &spine_sc.controls[door_idx];
    try std.testing.expectEqualStrings("command_bridge.dfs", door_ctrl.target_scene);
    try std.testing.expect(bridge_sc.findSpawn(door_ctrl.target_spawn) != null);

    const ret_idx = bridge_sc.findControlIdx("return_to_bridge_spine") orelse return error.TestUnexpectedResult;
    const ret_ctrl = &bridge_sc.controls[ret_idx];
    try std.testing.expectEqualStrings("bridge_spine.dfs", ret_ctrl.target_scene);
    try std.testing.expect(spine_sc.findSpawn(ret_ctrl.target_spawn) != null);

    var state = StateStore.init(gpa);
    defer state.deinit();

    // 1. Initially locked: activating door opens bridge_comms_console
    const init_eff = try activateControl(&spine_sc, door_idx, &state);
    try std.testing.expect(init_eff == .open_computer);

    // 2. Lock Astrogation L4 vector + run Pre-Check ONLY -> door must STILL be locked without clearance!
    const astro_idx = spine_sc.findComputerIdx("astrogation_console") orelse return error.TestUnexpectedResult;
    const comms_idx = spine_sc.findComputerIdx("bridge_comms_console") orelse return error.TestUnexpectedResult;
    _ = try executeComputerAction(&spine_sc, astro_idx, 0, &state);
    _ = try executeComputerAction(&spine_sc, comms_idx, 1, &state);
    try std.testing.expect(state.isSatisfied("bridge_precheck_ok"));
    try std.testing.expect(!state.isSatisfied("bridge_clearance_ok"));

    const precheck_only_eff = try activateControl(&spine_sc, door_idx, &state);
    try std.testing.expect(precheck_only_eff == .open_computer);

    // 3. Establish Command Bridge Clearance -> door is now enabled and begins transition!
    const clear_eff = try executeComputerAction(&spine_sc, comms_idx, 2, &state);
    try std.testing.expect(clear_eff.close_modal);
    try std.testing.expectEqual(@as(?usize, door_idx), clear_eff.look_at_ctrl_idx);
    try std.testing.expect(state.isSatisfied("bridge_precheck_ok & bridge_clearance_ok"));
    try std.testing.expectEqual(@as(?usize, null), activeProtocolStepIdx(&spine_sc.protocol.?, &state));

    const open_eff = try activateControl(&spine_sc, door_idx, &state);
    try std.testing.expect(open_eff == .begin_transition);
    try std.testing.expectEqual(door_idx, open_eff.begin_transition);
}

test "sim vars fill while active, stack with high flow, and clamp at overflow" {
    const gpa = std.testing.allocator;
    const dfs_parser = @import("scene/dfs_parser.zig");

    const src: [:0]const u8 =
        \\.{
        \\    .space = 1,
        \\    .name = "Sink Sim Test",
        \\    .vars = .{ .water_on = 0.0, .high = 0.0 },
        \\    .sims = .{
        \\        .{ .name = "level", .active_when = "water_on", .rate = 0.2, .decay = 0.4, .min = 0.0, .max = 1.0 },
        \\        .{ .name = "level", .active_when = "water_on & high", .rate = 0.4, .decay = 0.0, .min = 0.0, .max = 1.0 },
        \\    },
        \\}
    ;

    const parsed = try dfs_parser.parseScene(gpa, src, "sim.dfs");
    var sc = parsed.ok;
    defer sc.deinit();
    try std.testing.expectEqual(@as(usize, 2), sc.sims.len);

    var state = StateStore.init(gpa);
    defer state.deinit();
    try seedSceneDefaults(&sc, &state);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), state.get("level"), 1e-5);

    // Low flow: 0.2 per second, four 0.25 s steps -> 0.2.
    try state.set("water_on", 1.0);
    for (0..4) |_| try stepSimulations(&sc, &state, 0.25);
    try std.testing.expectApproxEqAbs(@as(f32, 0.2), state.get("level"), 1e-5);

    // High flow adds a second pump: (0.2 + 0.4) * 0.25 -> 0.35.
    try state.set("high", 1.0);
    try stepSimulations(&sc, &state, 0.25);
    try std.testing.expectApproxEqAbs(@as(f32, 0.35), state.get("level"), 1e-5);

    // The overflow drain caps the level instead of overflowing.
    for (0..20) |_| try stepSimulations(&sc, &state, 0.25);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), state.get("level"), 1e-5);

    // Water off: decay 0.4 per second, one 0.25 s step -> 0.9.
    try state.set("water_on", 0.0);
    try stepSimulations(&sc, &state, 0.25);
    try std.testing.expectApproxEqAbs(@as(f32, 0.9), state.get("level"), 1e-5);
    for (0..20) |_| try stepSimulations(&sc, &state, 0.25);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), state.get("level"), 1e-5);
}

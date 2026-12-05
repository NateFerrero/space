const std = @import("std");

/// Pure cursor visibility state machine shared with the GTK4/Wayland host bridge.
///
/// Rules:
/// 1. Hovering the title bar area (or fullscreen exit button) NEVER hides the cursor.
/// 2. Pressing Esc forces the cursor visible NO MATTER WHAT without exception for
///    the next 30 seconds (`ESC_REVEAL_DURATION_US`).
/// 3. Outside the title bar and the 30-second Esc window, the cursor is hidden
///    whenever the game window has focus, and shown whenever it does not.
/// 4. Once the 30-second Esc window expires, a currently-focused game window
///    immediately re-hides the cursor (unless hovering the title bar).
pub const CursorPolicy = extern struct {
    reveal_until_us: i64 = 0,
    window_focused: bool = false,
    reveal_active: bool = false,
    over_titlebar: bool = false,
    _pad: [5]u8 = .{ 0, 0, 0, 0, 0 },

    pub const ESC_REVEAL_DURATION_US: i64 = 30 * 1_000_000;

    comptime {
        std.debug.assert(@sizeOf(CursorPolicy) == 16);
        std.debug.assert(@alignOf(CursorPolicy) == 8);
    }

    pub fn expireIfElapsed(self: *CursorPolicy, now_us: i64) void {
        if (self.reveal_active and now_us >= self.reveal_until_us) {
            self.reveal_active = false;
            self.reveal_until_us = 0;
        }
    }

    pub fn setWindowFocused(self: *CursorPolicy, focused: bool, now_us: i64) void {
        self.expireIfElapsed(now_us);
        self.window_focused = focused;
    }

    pub fn setOverTitlebar(self: *CursorPolicy, over: bool) void {
        self.over_titlebar = over;
    }

    pub fn onEscapePressed(self: *CursorPolicy, now_us: i64) void {
        self.reveal_active = true;
        self.reveal_until_us = now_us + ESC_REVEAL_DURATION_US;
    }

    pub fn isForceVisible(self: *CursorPolicy, now_us: i64) bool {
        self.expireIfElapsed(now_us);
        return self.reveal_active;
    }

    pub fn shouldHideCursor(self: *CursorPolicy, now_us: i64) bool {
        if (self.over_titlebar) {
            return false;
        }
        if (self.isForceVisible(now_us)) {
            return false;
        }
        return self.window_focused;
    }

    /// Remaining milliseconds to arm a one-shot timeout so it wakes at or just
    /// after `reveal_until_us`, or 0 when no Esc override is active.
    pub fn remainingRevealMs(self: *CursorPolicy, now_us: i64) u32 {
        if (!self.isForceVisible(now_us)) return 0;
        const rem_us: u64 = @intCast(self.reveal_until_us - now_us);
        const ceil_ms: u64 = (rem_us + 999) / 1000;
        return @intCast(@min(ceil_ms + 1, std.math.maxInt(u32)));
    }
};

pub export fn df_cursor_policy_init(policy: ?*CursorPolicy) callconv(.c) void {
    if (policy) |p| p.* = .{};
}

pub export fn df_cursor_policy_set_window_focused(policy: ?*CursorPolicy, focused: bool, now_us: i64) callconv(.c) void {
    if (policy) |p| p.setWindowFocused(focused, now_us);
}

pub export fn df_cursor_policy_set_over_titlebar(policy: ?*CursorPolicy, over: bool) callconv(.c) void {
    if (policy) |p| p.setOverTitlebar(over);
}

pub export fn df_cursor_policy_on_escape(policy: ?*CursorPolicy, now_us: i64) callconv(.c) void {
    if (policy) |p| p.onEscapePressed(now_us);
}

pub export fn df_cursor_policy_is_force_visible(policy: ?*CursorPolicy, now_us: i64) callconv(.c) bool {
    const p = policy orelse return false;
    return p.isForceVisible(now_us);
}

pub export fn df_cursor_policy_should_hide(policy: ?*CursorPolicy, now_us: i64) callconv(.c) bool {
    const p = policy orelse return false;
    return p.shouldHideCursor(now_us);
}

pub export fn df_cursor_policy_remaining_ms(policy: ?*CursorPolicy, now_us: i64) callconv(.c) u32 {
    const p = policy orelse return 0;
    return p.remainingRevealMs(now_us);
}

test "cursor hides when window has focus and shows when unfocused" {
    var cp = CursorPolicy{};
    try std.testing.expect(!cp.shouldHideCursor(1_000_000));

    cp.setWindowFocused(true, 1_000_000);
    try std.testing.expect(cp.shouldHideCursor(1_000_000));

    cp.setWindowFocused(false, 2_000_000);
    try std.testing.expect(!cp.shouldHideCursor(2_000_000));

    cp.setWindowFocused(true, 3_000_000);
    try std.testing.expect(cp.shouldHideCursor(3_000_000));
}

test "esc forces cursor visible for 30s without exception, then focused window re-hides" {
    var cp = CursorPolicy{};
    const t0: i64 = 10_000_000;
    cp.setWindowFocused(true, t0);
    try std.testing.expect(cp.shouldHideCursor(t0));

    // Press Esc at t0 -> cursor shown immediately for [t0, t0 + 30s)
    cp.onEscapePressed(t0);
    try std.testing.expect(cp.isForceVisible(t0));
    try std.testing.expect(!cp.shouldHideCursor(t0));
    try std.testing.expectEqual(@as(u32, 30_001), cp.remainingRevealMs(t0));

    // Still force-visible halfway through and 1 microsecond before 30s
    try std.testing.expect(!cp.shouldHideCursor(t0 + 15_000_000));
    try std.testing.expect(!cp.shouldHideCursor(t0 + 29_999_999));
    try std.testing.expect(cp.isForceVisible(t0 + 29_999_999));

    // Unfocusing and refocusing mid-window does NOT cancel the 30s Esc override
    cp.setWindowFocused(false, t0 + 5_000_000);
    try std.testing.expect(!cp.shouldHideCursor(t0 + 5_000_000));
    cp.setWindowFocused(true, t0 + 8_000_000);
    try std.testing.expect(!cp.shouldHideCursor(t0 + 8_000_000));

    // Exactly at t0 + 30s, currently-focused window re-hides cursor
    const t_end = t0 + CursorPolicy.ESC_REVEAL_DURATION_US;
    try std.testing.expect(!cp.isForceVisible(t_end));
    try std.testing.expectEqual(@as(u32, 0), cp.remainingRevealMs(t_end));
    try std.testing.expect(cp.shouldHideCursor(t_end));
}

test "esc expiry while unfocused keeps cursor visible until window regains focus" {
    var cp = CursorPolicy{};
    const t0: i64 = 5_000_000;
    cp.setWindowFocused(true, t0);
    cp.onEscapePressed(t0);
    cp.setWindowFocused(false, t0 + 10_000_000);

    // 30s elapses while unfocused -> still visible
    const t_end = t0 + CursorPolicy.ESC_REVEAL_DURATION_US;
    try std.testing.expect(!cp.isForceVisible(t_end));
    try std.testing.expect(!cp.shouldHideCursor(t_end));

    // Regaining focus after 30s immediately hides cursor
    cp.setWindowFocused(true, t_end + 4_000_000);
    try std.testing.expect(cp.shouldHideCursor(t_end + 4_000_000));
}

test "repeated esc press extends the 30s reveal window from latest press" {
    var cp = CursorPolicy{};
    const t0: i64 = 1_000_000;
    cp.setWindowFocused(true, t0);
    cp.onEscapePressed(t0);

    // Press Esc again 12s later (e.g. closing drawer) -> extends to t0 + 42s
    const t1 = t0 + 12_000_000;
    cp.onEscapePressed(t1);
    try std.testing.expect(!cp.shouldHideCursor(t0 + 35_000_000));
    try std.testing.expect(!cp.shouldHideCursor(t1 + 29_999_999));
    try std.testing.expect(cp.shouldHideCursor(t1 + CursorPolicy.ESC_REVEAL_DURATION_US));
}

test "cursor is never hidden while over the title bar area" {
    var cp = CursorPolicy{};
    const t0: i64 = 1_000_000;
    cp.setWindowFocused(true, t0);
    try std.testing.expect(cp.shouldHideCursor(t0));

    cp.setOverTitlebar(true);
    try std.testing.expect(!cp.shouldHideCursor(t0));
    try std.testing.expect(!cp.shouldHideCursor(t0 + 60_000_000));

    cp.setOverTitlebar(false);
    try std.testing.expect(cp.shouldHideCursor(t0 + 60_000_000));
}

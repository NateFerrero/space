const std = @import("std");
const tablet_mod = @import("tablet.zig");
const Tablet = tablet_mod.Tablet;
const eink = @import("eink.zig");
const aeries_os = @import("aeries_os.zig");
const UiCtx = @import("../ui/core.zig").UiCtx;
const FontAtlas = @import("../ui/font.zig").FontAtlas;

fn clickVm(tab: *Tablet, vx: i16, vy: i16) void {
    tab.vm.setPointer(vx, vy, true, true, false);
    tab.step(0.016);
    tab.vm.setPointer(vx, vy, false, false, true);
    tab.step(0.016);
}

test "5-level RGB e-ink display strictly emits 0/25/50/75/100% channel levels" {
    var disp = eink.EinkDisplay{};
    for (0..256) |ci| {
        disp.setPixel(@intCast(ci % eink.WIDTH), @intCast(ci / eink.WIDTH), @intCast(ci));
    }

    // Check normal settled presentation, inverse flash phase, paper clear phase, and powered-off plate
    const phases = [_]f32{ 0.0, 0.16, 0.08 };
    for (phases) |ft| {
        disp.flash_timer = ft;
        const rgba = disp.presentToRgba();
        try std.testing.expectEqual(eink.NUM_PIXELS * 4, rgba.len);
        var i: usize = 0;
        while (i < rgba.len) : (i += 4) {
            try std.testing.expect(eink.isAllowedChannelByte(rgba[i + 0]));
            try std.testing.expect(eink.isAllowedChannelByte(rgba[i + 1]));
            try std.testing.expect(eink.isAllowedChannelByte(rgba[i + 2]));
            try std.testing.expectEqual(@as(u8, 255), rgba[i + 3]);
        }
    }

    disp.renderPoweredOffPlate();
    disp.flash_timer = 0.0;
    const off_rgba = disp.presentToRgba();
    var j: usize = 0;
    while (j < off_rgba.len) : (j += 4) {
        try std.testing.expect(eink.isAllowedChannelByte(off_rgba[j + 0]));
        try std.testing.expect(eink.isAllowedChannelByte(off_rgba[j + 1]));
        try std.testing.expect(eink.isAllowedChannelByte(off_rgba[j + 2]));
    }
}

test "AeriesOS Light Edition boots on real VM, handles hardware volume, power, and reboot" {
    const gpa = std.testing.allocator;
    var tab = try Tablet.create(gpa);
    defer tab.destroy();

    const syms = tab.rom.syms;
    try std.testing.expect(tab.loaded);
    try std.testing.expect(!tab.expanded);
    try std.testing.expect(tab.vm.powered);

    // First frame executes boot sequence (AppId.boot == 0)
    tab.step(0.05);
    try std.testing.expectEqual(@as(u8, aeries_os.AppId.boot), tab.vm.ram[syms.g_app]);
    try std.testing.expect(tab.vm.cycles_total > 100);

    // Advance past 1.3s POST -> transitions to AeriesOS Home Launcher (AppId.launcher == 1)
    for (0..30) |_| tab.step(0.05);
    try std.testing.expectEqual(@as(u8, aeries_os.AppId.launcher), tab.vm.ram[syms.g_app]);

    // Hardware volume controls clamp cleanly between 0% and 100% and latch OSD interrupt
    const init_vol = tab.vm.hw_volume;
    tab.vm.volumeUp();
    try std.testing.expectEqual(@min(init_vol + 10, 100), tab.vm.hw_volume);
    try std.testing.expect(tab.vm.hw_vol_changed);
    tab.step(0.016);
    try std.testing.expect(!tab.vm.hw_vol_changed); // OS acknowledged hardware volume interrupt

    for (0..12) |_| tab.vm.volumeDown();
    try std.testing.expectEqual(@as(u8, 0), tab.vm.hw_volume);

    // Hardware Power Off halts VM execution; Power On reboots AeriesOS from ROM
    tab.vm.powerOff();
    try std.testing.expect(!tab.vm.powered);
    const cyc_off = tab.vm.cycles_total;
    tab.step(0.10);
    try std.testing.expectEqual(cyc_off, tab.vm.cycles_total);

    tab.vm.powerOn();
    try std.testing.expect(tab.vm.powered);
    tab.step(0.05);
    try std.testing.expectEqual(@as(u8, aeries_os.AppId.boot), tab.vm.ram[syms.g_app]);

    // Load / Dismiss controls
    tab.setLoaded(false);
    try std.testing.expect(!tab.loaded);
    try std.testing.expect(tab.rgbaFrame() == null);
    tab.setLoaded(true);
    try std.testing.expect(tab.loaded);
    try std.testing.expect(tab.rgbaFrame() != null);
}

test "Mancala minigame executes stone sowing, extra turn, and AI turn in VM bytecode" {
    const gpa = std.testing.allocator;
    var tab = try Tablet.create(gpa);
    defer tab.destroy();
    const syms = tab.rom.syms;

    // Boot to launcher
    for (0..30) |_| tab.step(0.05);
    try std.testing.expectEqual(@as(u8, aeries_os.AppId.launcher), tab.vm.ram[syms.g_app]);

    // Click Mancala card (page 0, col 0 row 0: x=10..118, y=36..108)
    clickVm(tab, 40, 60);
    try std.testing.expectEqual(@as(u8, aeries_os.AppId.mancala), tab.vm.ram[syms.g_app]);

    // Verify initial board: 4 stones per pit, 0 in stores
    for (0..6) |i| {
        try std.testing.expectEqual(@as(u8, 4), tab.vm.ram[syms.g_pits + i]);
        try std.testing.expectEqual(@as(u8, 4), tab.vm.ram[syms.g_pits + 7 + i]);
    }
    try std.testing.expectEqual(@as(u8, 0), tab.vm.ram[syms.g_pits + 6]);
    try std.testing.expectEqual(@as(u8, 0), tab.vm.ram[syms.g_pits + 13]);

    // Click South Pit 2 (x = 69 + 2*38 + 16 = 161, y = 155):
    // 4 stones land in pits 3, 4, 5, and 6 (Player Store) -> grants Extra Turn!
    clickVm(tab, 161, 155);
    for (0..20) |_| tab.step(0.05);

    try std.testing.expectEqual(@as(u8, 0), tab.vm.ram[syms.g_mancala_hand]);
    try std.testing.expectEqual(@as(u8, 0), tab.vm.ram[syms.g_pits + 2]);
    try std.testing.expectEqual(@as(u8, 5), tab.vm.ram[syms.g_pits + 3]);
    try std.testing.expectEqual(@as(u8, 5), tab.vm.ram[syms.g_pits + 4]);
    try std.testing.expectEqual(@as(u8, 5), tab.vm.ram[syms.g_pits + 5]);
    try std.testing.expectEqual(@as(u8, 1), tab.vm.ram[syms.g_pits + 6]);
    try std.testing.expectEqual(@as(u8, 0), tab.vm.ram[syms.g_mancala_turn]); // Still Player 1's turn!
    try std.testing.expectEqual(@as(u8, 1), tab.vm.ram[syms.g_mancala_status]); // Extra Turn status!

    // Now sow South Pit 5 (x = 69 + 5*38 + 16 = 275, y = 155) -> switches turn to Aeries AI,
    // which thinks and executes a North move automatically!
    clickVm(tab, 275, 155);
    for (0..55) |_| tab.step(0.05);
    try std.testing.expect(tab.vm.ram[syms.g_pits + 13] >= 1); // AI scored in North store!
}

test "Mini Notes app edits text and persists across VM hardware reboot via NVRAM" {
    const gpa = std.testing.allocator;
    var tab = try Tablet.create(gpa);
    defer tab.destroy();
    const syms = tab.rom.syms;

    for (0..30) |_| tab.step(0.05);

    // Click Notes card (page 0, col 2 row 0: x=242..350, y=36..108)
    clickVm(tab, 280, 60);
    try std.testing.expectEqual(@as(u8, aeries_os.AppId.notes), tab.vm.ram[syms.g_app]);

    // Select Note 3 tab (x=40, y = 26 + 2*32 + 14 = 104)
    clickVm(tab, 40, 104);
    try std.testing.expectEqual(@as(u8, 2), tab.vm.ram[syms.g_active_note]);

    // Type "HI!" + Wrong char 'X' + Backspace + '\n' + 'O' + 'K'
    tab.vm.pushKey(72, 'H');
    tab.vm.pushKey(73, 'I');
    tab.vm.pushKey(0, '!');
    tab.vm.pushKey(88, 'X');
    tab.vm.pushKey(5, 8); // Key.backspace == 5
    tab.vm.pushKey(3, '\r'); // Key.enter == 3
    tab.vm.pushKey(79, 'O');
    tab.vm.pushKey(75, 'K');
    tab.step(0.05);

    const slot2_addr: usize = @as(usize, syms.g_notes_buf) + 2 * @as(usize, aeries_os.NOTE_SLOT_SIZE);
    try std.testing.expectEqual(@as(u8, 6), tab.vm.ram[slot2_addr + 1]);
    try std.testing.expectEqualStrings("HI!\nOK", tab.vm.ram[slot2_addr + 2 .. slot2_addr + 8]);

    // Cold-reboot the virtual machine (wipes RAM, reloads ROM, preserves 4KB NVRAM!)
    tab.vm.reboot();
    try std.testing.expectEqual(@as(u8, 0), tab.vm.ram[slot2_addr + 2]); // RAM wiped prior to boot init

    for (0..30) |_| tab.step(0.05); // Boot AeriesOS -> reloads NVRAM!
    try std.testing.expectEqual(@as(u8, 2), tab.vm.ram[syms.g_active_note]);
    try std.testing.expectEqual(@as(u8, 6), tab.vm.ram[slot2_addr + 1]);
    try std.testing.expectEqualStrings("HI!\nOK", tab.vm.ram[slot2_addr + 2 .. slot2_addr + 8]);
}

test "in-game cursor controls tablet OS and renders real E-Ink cursor when over floating or full screen" {
    const gpa = std.testing.allocator;
    var tab = try Tablet.create(gpa);
    defer tab.destroy();

    var ui = UiCtx.init(gpa);
    defer ui.deinit();
    const dummy_atlas = FontAtlas{};

    // Boot AeriesOS past POST to Home Launcher
    for (0..30) |_| tab.step(0.05);
    tab.vm.display.flash_timer = 0.0;

    // 1. Pointer in 3D room (off tablet) -> not controlling tablet OS
    ui.beginFrame(1360, 840);
    ui.input.mouse_x = 400;
    ui.input.mouse_y = 300;
    _ = tab.drawUi(&ui, &dummy_atlas, 0.0);
    ui.endFrame();
    tab.step(0.016);
    try std.testing.expect(!tab.isControllingOs());
    try std.testing.expectEqual(@as(i16, -1), tab.vm.ptr_x);

    const bg_pixel_before = tab.vm.display.vram[10 * eink.WIDTH + 180]; // Top bar (Col.black)
    try std.testing.expectEqual(eink.Col.black, bg_pixel_before);

    // 2. Move pointer over Floating Tablet screen (bottom-right card: scr_r at x=1092..1332, y=598..758)
    // Hovering top-center of floating screen maps to ~(180, 8) on the 360x240 E-Ink display
    ui.beginFrame(1360, 840);
    ui.input.mouse_x = 1212;
    ui.input.mouse_y = 604;
    ui.input.mouse_down = false;
    _ = tab.drawUi(&ui, &dummy_atlas, 0.0);
    ui.endFrame();
    try std.testing.expect(tab.isControllingOs());
    try std.testing.expect(tab.vm.ptr_x >= 175 and tab.vm.ptr_x <= 185);
    try std.testing.expect(tab.vm.ptr_y >= 6 and tab.vm.ptr_y <= 12);

    const cx: usize = @intCast(tab.vm.ptr_x);
    const cy: usize = @intCast(tab.vm.ptr_y);
    tab.step(0.016);

    // Interior pixel (cx + 1, cy + 2) of the 11x16 OS arrow cursor is crisp paper-white over the black top bar
    try std.testing.expectEqual(eink.Col.white, tab.vm.display.vram[(cy + 2) * eink.WIDTH + (cx + 1)]);

    // Pressing mouse down shifts OS cursor interior to tactile amber while strictly keeping 5-level RGB bytes
    ui.beginFrame(1360, 840);
    ui.input.mouse_x = 1212;
    ui.input.mouse_y = 604;
    ui.input.mouse_down = true;
    _ = tab.drawUi(&ui, &dummy_atlas, 0.0);
    ui.endFrame();
    tab.step(0.016);
    try std.testing.expectEqual(eink.Col.amber, tab.vm.display.vram[(cy + 2) * eink.WIDTH + (cx + 1)]);

    const rgba = tab.rgbaFrame().?;
    var idx: usize = 0;
    while (idx < rgba.len) : (idx += 4) {
        try std.testing.expect(eink.isAllowedChannelByte(rgba[idx + 0]));
        try std.testing.expect(eink.isAllowedChannelByte(rgba[idx + 1]));
        try std.testing.expect(eink.isAllowedChannelByte(rgba[idx + 2]));
    }

    // 3. Expand to Full View: center of viewport is inside full screen -> controls OS; hardware rail does not
    tab.expanded = true;
    ui.beginFrame(1360, 840);
    ui.input.mouse_x = 600;
    ui.input.mouse_y = 420;
    ui.input.mouse_down = false;
    _ = tab.drawUi(&ui, &dummy_atlas, 0.0);
    ui.endFrame();
    try std.testing.expect(tab.isControllingOs());

    // Moving onto right-side hardware pod or powering off releases OS cursor back to glowing attention point
    tab.vm.powerOff();
    ui.beginFrame(1360, 840);
    _ = tab.drawUi(&ui, &dummy_atlas, 0.0);
    ui.endFrame();
    try std.testing.expect(!tab.isControllingOs());
}

test "Nav Map app launches from AeriesOS, switches visited maps, and zooms to current location" {
    const gpa = std.testing.allocator;
    var tab = try Tablet.create(gpa);
    defer tab.destroy();
    const syms = tab.rom.syms;
    const map_ui_mod = tablet_mod.map_ui_mod;

    // Boot to launcher
    for (0..30) |_| tab.step(0.05);
    try std.testing.expectEqual(@as(u8, aeries_os.AppId.launcher), tab.vm.ram[syms.g_app]);

    // Click NAV MAP card (page 0, col 2 row 1: x=242..350, y=116..188)
    clickVm(tab, 280, 145);
    try std.testing.expectEqual(@as(u8, aeries_os.AppId.map), tab.vm.ram[syms.g_app]);

    // Snapshot with Deck B (current) and Quincy (visited), player in Bay 04, ship in Cargo Bay 02
    var snap = map_ui_mod.MapSnapshot{
        .current_map = .deck_b,
        .active_room_id = 0,
        .player_x = -3.5,
        .player_z = 12.7,
        .player_yaw_deg = 0.0,
        .ship_loc = .deck_b,
        .ship_x = 8.64,
        .ship_z = 0.0,
        .available_mask = map_ui_mod.MapId.deck_b.bit() | map_ui_mod.MapId.quincy.bit(),
        .quincy_loaded_tiles = 1 << 12,
    };
    snap.setZoneLabel("Bay 04 Office");

    tab.syncMap(&snap);
    try std.testing.expect(tab.map_ui.active);
    try std.testing.expectEqual(map_ui_mod.MapId.deck_b, tab.map_ui.viewed_map);

    // Switch to Quincy tab (second available tab: x = 4 + 68 + 3 = 75, w = 68, y = 39..55)
    tab.vm.setPointer(95, 47, true, true, false);
    tab.step(0.016);
    tab.syncMap(&snap);
    tab.vm.setPointer(95, 47, false, false, true);
    tab.step(0.016);
    tab.syncMap(&snap);
    try std.testing.expectEqual(map_ui_mod.MapId.quincy, tab.map_ui.viewed_map);

    // Zoom in (+) on Quincy
    const z_before = tab.map_ui.px_per_m;
    tab.vm.setPointer(310, 29, true, true, false);
    tab.step(0.016);
    tab.syncMap(&snap);
    tab.vm.setPointer(310, 29, false, false, true);
    tab.step(0.016);
    tab.syncMap(&snap);
    try std.testing.expect(tab.map_ui.px_per_m > z_before);

    // Click [HERE] (x=188..236, y=21..37) -> switches back to Deck B and zooms to player
    tab.vm.setPointer(210, 29, true, true, false);
    tab.step(0.016);
    tab.syncMap(&snap);
    tab.vm.setPointer(210, 29, false, false, true);
    tab.step(0.016);
    tab.syncMap(&snap);
    try std.testing.expectEqual(map_ui_mod.MapId.deck_b, tab.map_ui.viewed_map);
    try std.testing.expect(tab.map_ui.follow_player);
    try std.testing.expectApproxEqAbs(snap.player_x, tab.map_ui.cam_x, 0.01);
    try std.testing.expectApproxEqAbs(snap.player_z, tab.map_ui.cam_z, 0.01);

    // Verify 5-level RGB output invariant holds for the rendered map frame
    const rgba = tab.rgbaFrame().?;
    var i: usize = 0;
    while (i < rgba.len) : (i += 4) {
        try std.testing.expect(eink.isAllowedChannelByte(rgba[i + 0]));
        try std.testing.expect(eink.isAllowedChannelByte(rgba[i + 1]));
        try std.testing.expect(eink.isAllowedChannelByte(rgba[i + 2]));
    }
}

test "Bank app dispatches Quincy emergency fuel drone requests cleanly" {
    const gpa = std.testing.allocator;
    const state_mod = @import("../scene/state.zig");
    const bank_mod = @import("../bank.zig");
    const vehicle_mod = @import("../vehicle.zig");

    var tab = try Tablet.create(gpa);
    defer tab.destroy();
    const syms = tab.rom.syms;

    var st = state_mod.StateStore.init(gpa);
    defer st.deinit();
    vehicle_mod.seedEconomy(&st);
    bank_mod.seedDefaults(&st);
    try std.testing.expect(bank_mod.configure(&st, 0, 1234));
    try st.setEx(vehicle_mod.FUEL_VAR, 0.0, true);
    try st.setRuntime(bank_mod.QUINCY_DRONE_AVAIL_VAR, 1.0, true);

    var sess = bank_mod.Session{ .unlocked = true };

    // Boot to launcher and open Bank app directly via VM app slot
    for (0..30) |_| tab.step(0.05);
    tab.vm.ram[syms.g_app] = aeries_os.AppId.bank;
    _ = tab.syncBank(&st, &sess);
    try std.testing.expect(tab.bank_ui.active);

    // Click Emergency Reserve (+35%, 45 CR) button at (80, 160)
    tab.vm.setPointer(80, 160, true, true, false);
    tab.step(0.016);
    _ = tab.syncBank(&st, &sess);
    tab.vm.setPointer(80, 160, false, false, true);
    tab.step(0.016);
    const persist1 = tab.syncBank(&st, &sess);
    try std.testing.expect(persist1);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), st.get(bank_mod.DRONE_FUEL_REQUEST_VAR), 1e-4);

    // Reset and click Full Tank (85 CR) button at (260, 160)
    try st.setEx(bank_mod.DRONE_FUEL_REQUEST_VAR, 0.0, true);
    tab.vm.setPointer(260, 160, true, true, false);
    tab.step(0.016);
    _ = tab.syncBank(&st, &sess);
    tab.vm.setPointer(260, 160, false, false, true);
    tab.step(0.016);
    const persist2 = tab.syncBank(&st, &sess);
    try std.testing.expect(persist2);
    try std.testing.expectApproxEqAbs(@as(f32, 2.0), st.get(bank_mod.DRONE_FUEL_REQUEST_VAR), 1e-4);

    // Verify 5-level e-ink RGB invariant
    const rgba = tab.rgbaFrame().?;
    var i: usize = 0;
    while (i < rgba.len) : (i += 4) {
        try std.testing.expect(eink.isAllowedChannelByte(rgba[i + 0]));
        try std.testing.expect(eink.isAllowedChannelByte(rgba[i + 1]));
        try std.testing.expect(eink.isAllowedChannelByte(rgba[i + 2]));
    }
}

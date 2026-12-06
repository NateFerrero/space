const std = @import("std");
const Allocator = std.mem.Allocator;
const eink = @import("eink.zig");
const Col = eink.Col;
const vm_mod = @import("vm.zig");
const MMIO = vm_mod.MMIO;
const SysTrap = vm_mod.SysTrap;
const Asm = @import("asm.zig").Asm;

pub const AppId = struct {
    pub const boot: i32 = 0;
    pub const launcher: i32 = 1;
    pub const mancala: i32 = 2;
    pub const relay: i32 = 3;
    pub const notes: i32 = 4;
    pub const specs: i32 = 5;
    pub const bank: i32 = 6;
    pub const map: i32 = 7;
};

pub const NVRAM_MAGIC: i32 = 0x544F4E41; // "ANOT"
pub const NOTE_SLOT_SIZE: u16 = 256;
pub const NOTE_MAX_CHARS: i32 = 220;

/// Addresses of key guest OS globals in VM RAM (exposed for inspection and unit tests).
pub const OsSymbols = struct {
    g_app: u16,
    g_launcher_page: u16,
    g_pits: u16,
    g_mancala_turn: u16,
    g_mancala_hand: u16,
    g_mancala_2p: u16,
    g_mancala_status: u16,
    g_active_note: u16,
    g_notes_buf: u16,
};

pub const BuiltRom = struct {
    bytes: []u8,
    syms: OsSymbols,

    pub fn deinit(self: *BuiltRom, gpa: Allocator) void {
        gpa.free(self.bytes);
    }
};

/// Compiles the complete "AeriesOS Light Edition" operating system, Mancala,
/// Relay 5x5 minigame, Mini Notes app, and 5-level RGB VM inspector into AeriesVM bytecode.
pub fn compileRom(gpa: Allocator) !BuiltRom {
    var a = Asm.init(gpa);
    defer a.deinit();

    // -------------------------------------------------------------------------
    // Allocate Guest OS & App Globals in VM BSS (0x8000..0xEFFF)
    // -------------------------------------------------------------------------
    const g_app = a.globalU8();
    const g_launcher_page = a.globalU8();
    const g_boot_stage = a.globalU8();
    const g_mx = a.globalI32();
    const g_my = a.globalI32();
    const g_mclick = a.globalU8();
    const g_vol_osd_until = a.globalI32();

    // Mancala state
    const g_pits = a.global(14); // 0..5 P1 south, 6 P1 store, 7..12 AI/P2 north, 13 AI/P2 store
    const g_m_turn = a.globalU8(); // 0 = P1, 1 = AI/P2
    const g_m_2p = a.globalU8(); // 0 = vs AI, 1 = 2P
    const g_m_hand = a.globalU8(); // stones currently being sown
    const g_m_cur_pit = a.globalU8();
    const g_m_owner = a.globalU8();
    const g_m_status = a.globalU8(); // 0=play, 1=extra_turn, 2=captured, 3=game_over
    const g_m_winner = a.globalU8(); // 0=P1, 1=P2/AI, 2=Tie
    const g_m_step_ms = a.globalI32();
    const g_m_ai_ms = a.globalI32();

    // Relay 5x5 minigame state
    const g_relay_grid = a.global(25);
    const g_relay_moves = a.globalI32();
    const g_relay_level = a.globalI32();
    const g_relay_won = a.globalU8();

    // Mini Notes state (mirrors NVRAM layout at nvram[0..1040])
    const g_nv_header = a.global(16); // [0..4] magic i32, [4] active_note u8
    const g_notes_buf = a.global(NOTE_SLOT_SIZE * 4); // 4 * 256 bytes: [0]=tag, [1]=len, [2..]=ascii

    // Constant lookup tables in .rodata
    const stone_colors_ro = a.constBytes(&.{
        Col.teal,
        Col.rust,
        Col.jade,
        Col.amber,
        Col.plum,
        Col.cobalt,
    });
    const note_tag_colors_ro = a.constBytes(&.{
        Col.white,
        eink.rgb5(4, 4, 2),
        eink.rgb5(3, 4, 3),
        eink.rgb5(2, 3, 4),
        eink.rgb5(4, 3, 3),
    });
    const default_note_0 = a.str("Bay 04 Pad:\n- Play Mancala vs AI\n- Test 5-lvl RGB e-ink\n- Notes save to NVRAM!");
    const default_note_1 = a.str("AeriesOS Light:\nLevels: 0 25 50 75 100%\n5x5x5 = 125 RGB colors\nSurvives reboot!");

    // -------------------------------------------------------------------------
    // Entry Point at PC = 0x0000: Cold Boot Initialization + OS Event Loop
    // -------------------------------------------------------------------------
    try a.call("os_boot_init");

    var main_loop = a.beginWhile();
    a.push(1);
    a.condWhile(&main_loop);
    {
        try a.call("os_poll_inputs");

        a.getGlobal8(g_app);
        a.push(AppId.boot);
        a.eq();
        var if_boot = a.beginIf();
        {
            try a.call("app_boot_frame");
        }
        a.beginElse(&if_boot);
        {
            a.getGlobal8(g_app);
            a.push(AppId.launcher);
            a.eq();
            var if_home = a.beginIf();
            {
                try a.call("app_launcher_frame");
            }
            a.beginElse(&if_home);
            {
                a.getGlobal8(g_app);
                a.push(AppId.mancala);
                a.eq();
                var if_man = a.beginIf();
                {
                    try a.call("app_mancala_frame");
                }
                a.beginElse(&if_man);
                {
                    a.getGlobal8(g_app);
                    a.push(AppId.relay);
                    a.eq();
                    var if_rel = a.beginIf();
                    {
                        try a.call("app_relay_frame");
                    }
                    a.beginElse(&if_rel);
                    {
                        a.getGlobal8(g_app);
                        a.push(AppId.notes);
                        a.eq();
                        var if_not = a.beginIf();
                        {
                            try a.call("app_notes_frame");
                        }
                        a.beginElse(&if_not);
                        {
                            a.getGlobal8(g_app);
                            a.push(AppId.specs);
                            a.eq();
                            var if_spec = a.beginIf();
                            {
                                try a.call("app_specs_frame");
                            }
                            a.beginElse(&if_spec);
                            {
                                a.getGlobal8(g_app);
                                a.push(AppId.bank);
                                a.eq();
                                var if_bank = a.beginIf();
                                {
                                    // Bank UI is painted by the host after the VM frame.
                                    try a.call("app_bank_frame");
                                }
                                a.beginElse(&if_bank);
                                {
                                    // Map UI is painted by the host after the VM frame.
                                    try a.call("app_map_frame");
                                }
                                a.endIf(if_bank);
                            }
                            a.endIf(if_spec);
                        }
                        a.endIf(if_not);
                    }
                    a.endIf(if_rel);
                }
                a.endIf(if_man);
            }
            a.endIf(if_home);

            try a.call("draw_top_bar");
        }
        a.endIf(if_boot);

        try a.call("draw_volume_osd");
        try a.call("draw_os_cursor");
        a.yieldFrame();
    }
    a.endWhile(main_loop);

    // =========================================================================
    // Helper: point_in_rect(x, y, rx, ry, rw, rh) -> 1 or 0
    // =========================================================================
    try a.defFn("point_in_rect", 6, 6);
    {
        a.getLocal(0);
        a.getLocal(2);
        a.ge();
        const ok1 = a.beginIf();
        {
            a.getLocal(0);
            a.getLocal(2);
            a.getLocal(4);
            a.add();
            a.lt();
            const ok2 = a.beginIf();
            {
                a.getLocal(1);
                a.getLocal(3);
                a.ge();
                const ok3 = a.beginIf();
                {
                    a.getLocal(1);
                    a.getLocal(3);
                    a.getLocal(5);
                    a.add();
                    a.lt();
                    const ok4 = a.beginIf();
                    {
                        a.push(1);
                        a.retVal();
                    }
                    a.endIf(ok4);
                }
                a.endIf(ok3);
            }
            a.endIf(ok2);
        }
        a.endIf(ok1);
        a.push(0);
        a.retVal();
    }

    // =========================================================================
    // Helper: clicked_rect(rx, ry, rw, rh) -> 1 or 0
    // =========================================================================
    try a.defFn("clicked_rect", 4, 4);
    {
        a.getGlobal8(g_mclick);
        const if_c = a.beginIf();
        {
            a.getGlobal32(g_mx);
            a.getGlobal32(g_my);
            a.getLocal(0);
            a.getLocal(1);
            a.getLocal(2);
            a.getLocal(3);
            try a.call("point_in_rect");
            a.retVal();
        }
        a.endIf(if_c);
        a.push(0);
        a.retVal();
    }

    // =========================================================================
    // Helper: draw_btn(x, y, w, h, str_addr, str_off_x, fill_col, txt_col)
    // =========================================================================
    try a.defFn("draw_btn", 8, 8);
    {
        // 1px crisp e-ink drop shadow
        a.getLocal(0);
        a.push(1);
        a.add();
        a.getLocal(1);
        a.push(1);
        a.add();
        a.getLocal(2);
        a.getLocal(3);
        a.push(3);
        a.push(Col.black);
        a.push(Col.black);
        a.sys(.gfx_round_rect);

        // Button face
        a.getLocal(0);
        a.getLocal(1);
        a.getLocal(2);
        a.getLocal(3);
        a.push(3);
        a.getLocal(6);
        a.push(Col.black);
        a.sys(.gfx_round_rect);

        // Label
        a.getLocal(0);
        a.getLocal(5);
        a.add();
        a.getLocal(1);
        a.getLocal(3);
        a.push(7);
        a.sub();
        a.push(2);
        a.div();
        a.add();
        a.getLocal(4);
        a.push(32);
        a.getLocal(7);
        a.push(1);
        a.sys(.gfx_text);
        a.ret();
    }

    // =========================================================================
    // OS Boot Init: Init Mancala, Relay, and Load/Seed NVRAM Notes
    // =========================================================================
    try a.defFn("os_boot_init", 0, 0);
    {
        a.putGlobal8Imm(g_app, AppId.boot);
        a.putGlobal8Imm(g_launcher_page, 0);
        a.putGlobal8Imm(g_boot_stage, 0);
        a.putGlobal32Imm(g_vol_osd_until, 0);
        try a.call("mancala_reset");
        a.putGlobal32Imm(g_relay_level, 1);
        try a.call("relay_init_level");
        try a.call("notes_init_nvram");
        a.ret();
    }

    // =========================================================================
    // OS Input Polling & Hardware Volume OSD Latch
    // =========================================================================
    try a.defFn("os_poll_inputs", 0, 1);
    {
        a.getMmio16(MMIO.PTR_X);
        a.setGlobal32(g_mx);
        a.getMmio16(MMIO.PTR_Y);
        a.setGlobal32(g_my);

        a.getGlobal8(MMIO.PTR_BTN);
        a.push(2);
        a.bitAnd();
        a.push(0);
        a.ne();
        a.setGlobal8(g_mclick);

        // Check hardware volume rocker interrupt latch
        a.getGlobal8(MMIO.VOL_CHANGED);
        const if_vc = a.beginIf();
        {
            a.putGlobal8Imm(MMIO.VOL_CHANGED, 0);
            a.getGlobal32(MMIO.UPTIME_MS);
            a.push(1600);
            a.add();
            a.setGlobal32(g_vol_osd_until);
        }
        a.endIf(if_vc);

        // Top-left [< HOME] button hit test when inside an app (x: 0..62, y: 0..20)
        a.getGlobal8(g_app);
        a.push(AppId.mancala);
        a.ge();
        const if_in_app = a.beginIf();
        {
            a.push(0);
            a.push(0);
            a.push(62);
            a.push(20);
            try a.call("clicked_rect");
            const if_home_btn = a.beginIf();
            {
                a.putGlobal8Imm(g_app, AppId.launcher);
                a.putGlobal8Imm(g_mclick, 0);
                a.push(0);
                a.sys(.eink_refresh);
                emitBeep(&a, 520, 28, 1);
            }
            a.endIf(if_home_btn);
        }
        a.endIf(if_in_app);

        a.ret();
    }

    // =========================================================================
    // Top System Bar + Hardware Volume OSD
    // =========================================================================
    try a.defFn("draw_top_bar", 0, 2); // local0 = vol, local1 = i
    {
        emitRect(&a, 0, 0, 360, 19, Col.black);
        emitRect(&a, 0, 19, 360, 1, Col.dark);

        a.getGlobal8(g_app);
        a.push(AppId.launcher);
        a.eq();
        var if_launcher = a.beginIf();
        {
            // 5-level semi-color AeriesOS emblem
            emitRect(&a, 6, 5, 4, 9, Col.teal);
            emitRect(&a, 10, 5, 4, 9, Col.amber);
            emitText(&a, 18, 6, "AeriesOS Light Edition", Col.white, 1);
        }
        a.beginElse(&if_launcher);
        {
            // [< HOME] button in top bar
            a.push(3);
            a.push(2);
            a.push(54);
            a.push(15);
            a.push(2);
            a.push(Col.white);
            a.push(Col.silver);
            a.sys(.gfx_round_rect);
            emitText(&a, 9, 6, "< HOME", Col.black, 1);

            a.getGlobal8(g_app);
            a.push(AppId.mancala);
            a.eq();
            var if_m = a.beginIf();
            {
                emitText(&a, 66, 6, "MANCALA // KALAH", Col.white, 1);
            }
            a.beginElse(&if_m);
            {
                a.getGlobal8(g_app);
                a.push(AppId.relay);
                a.eq();
                var if_r = a.beginIf();
                {
                    emitText(&a, 66, 6, "RELAY GRID 5x5", Col.white, 1);
                }
                a.beginElse(&if_r);
                {
                    a.getGlobal8(g_app);
                    a.push(AppId.notes);
                    a.eq();
                    var if_n = a.beginIf();
                    {
                        emitText(&a, 66, 6, "MINI NOTES", Col.white, 1);
                    }
                    a.beginElse(&if_n);
                    {
                        a.getGlobal8(g_app);
                        a.push(AppId.specs);
                        a.eq();
                        var if_s = a.beginIf();
                        {
                            emitText(&a, 66, 6, "5-LVL RGB // VM", Col.white, 1);
                        }
                        a.beginElse(&if_s);
                        {
                            emitText(&a, 66, 6, "CREW BANK", Col.white, 1);
                        }
                        a.endIf(if_s);
                    }
                    a.endIf(if_n);
                }
                a.endIf(if_r);
            }
            a.endIf(if_m);
        }
        a.endIf(if_launcher);

        // Right-aligned hardware volume readout
        a.getGlobal8(MMIO.VOLUME);
        a.setLocal(0);
        emitText(&a, 274, 6, "VOL", Col.silver, 1);

        a.getLocal(0);
        a.push(0);
        a.eq();
        var if_mute = a.beginIf();
        {
            emitText(&a, 298, 6, "MUTE", Col.amber, 1);
        }
        a.beginElse(&if_mute);
        {
            a.push(298);
            a.push(6);
            a.getLocal(0);
            a.push(Col.white);
            a.push(1);
            a.sys(.gfx_int);
            a.getLocal(0);
            a.push(100);
            a.ge();
            var if_100 = a.beginIf();
            {
                emitText(&a, 317, 6, "%", Col.silver, 1);
            }
            a.beginElse(&if_100);
            {
                emitText(&a, 311, 6, "%", Col.silver, 1);
            }
            a.endIf(if_100);
        }
        a.endIf(if_mute);

        // Mini 5-bar volume meter (x = 334..354)
        a.push(0);
        a.setLocal(1);
        var w_bars = a.beginWhile();
        a.getLocal(1);
        a.push(5);
        a.lt();
        a.condWhile(&w_bars);
        {
            // bar x = 334 + i*4, y = 13 - i*2, h = 2 + i*2
            a.push(334);
            a.getLocal(1);
            a.push(4);
            a.mul();
            a.add();

            a.push(13);
            a.getLocal(1);
            a.push(2);
            a.mul();
            a.sub();

            a.push(3);

            a.push(2);
            a.getLocal(1);
            a.push(2);
            a.mul();
            a.add();

            // Lit if vol > i * 20
            a.getLocal(0);
            a.getLocal(1);
            a.push(20);
            a.mul();
            a.gt();
            var if_lit = a.beginIf();
            {
                a.push(Col.teal);
            }
            a.beginElse(&if_lit);
            {
                a.push(Col.dark);
            }
            a.endIf(if_lit);
            a.sys(.gfx_rect);

            a.getLocal(1);
            a.push(1);
            a.add();
            a.setLocal(1);
        }
        a.endWhile(w_bars);

        a.ret();
    }

    try a.defFn("draw_volume_osd", 0, 2); // local0=vol, local1=i
    {
        a.getGlobal32(g_vol_osd_until);
        a.getGlobal32(MMIO.UPTIME_MS);
        a.gt();
        const if_show = a.beginIf();
        {
            a.getGlobal8(MMIO.VOLUME);
            a.setLocal(0);

            emitRoundRect(&a, 86, 26, 192, 32, 4, Col.black, Col.black);
            emitRoundRect(&a, 84, 24, 192, 32, 4, Col.white, Col.black);
            emitText(&a, 94, 30, "HW VOLUME:", Col.black, 1);

            a.getLocal(0);
            a.push(0);
            a.eq();
            var if_m = a.beginIf();
            {
                emitText(&a, 160, 30, "MUTED (0%)", Col.rust, 1);
            }
            a.beginElse(&if_m);
            {
                a.push(160);
                a.push(30);
                a.getLocal(0);
                a.push(Col.black);
                a.push(1);
                a.sys(.gfx_int);
                emitText(&a, 180, 30, "%", Col.black, 1);
            }
            a.endIf(if_m);

            // 10-step volume bar
            a.push(0);
            a.setLocal(1);
            var wb = a.beginWhile();
            a.getLocal(1);
            a.push(10);
            a.lt();
            a.condWhile(&wb);
            {
                a.push(94);
                a.getLocal(1);
                a.push(17);
                a.mul();
                a.add();
                a.push(42);
                a.push(14);
                a.push(8);

                a.getLocal(0);
                a.getLocal(1);
                a.push(10);
                a.mul();
                a.gt();
                var if_seg = a.beginIf();
                {
                    a.push(Col.teal);
                }
                a.beginElse(&if_seg);
                {
                    a.push(Col.silver);
                }
                a.endIf(if_seg);
                a.sys(.gfx_rect);

                a.getLocal(1);
                a.push(1);
                a.add();
                a.setLocal(1);
            }
            a.endWhile(wb);
        }
        a.endIf(if_show);
        a.ret();
    }

    // =========================================================================
    // AeriesOS E-Ink Pointer Cursor (rendered whenever host pointer is on slate)
    // =========================================================================
    try a.defFn("draw_os_cursor", 0, 0);
    {
        a.getGlobal32(g_mx);
        a.push(0);
        a.ge();
        const if_vis_x = a.beginIf();
        {
            a.getGlobal32(g_my);
            a.push(0);
            a.ge();
            const if_vis_y = a.beginIf();
            {
                a.getGlobal32(g_mx);
                a.getGlobal32(g_my);
                a.getGlobal8(MMIO.PTR_BTN);
                a.push(1);
                a.bitAnd();
                a.sys(.gfx_cursor);
            }
            a.endIf(if_vis_y);
        }
        a.endIf(if_vis_x);
        a.ret();
    }

    // =========================================================================
    // Screen 0: AeriesOS Light Edition Boot Sequence & 5-Level POST
    // =========================================================================
    try a.defFn("app_boot_frame", 0, 3); // l0 = ms, l1 = i, l2 = prog_w
    {
        a.getGlobal32(MMIO.UPTIME_MS);
        a.setLocal(0);

        // 3-note rising piezo boot chime
        a.getGlobal8(g_boot_stage);
        a.push(0);
        a.eq();
        const if_c0 = a.beginIf();
        {
            a.putGlobal8Imm(g_boot_stage, 1);
            emitBeep(&a, 440, 55, 1);
        }
        a.endIf(if_c0);

        a.getLocal(0);
        a.push(240);
        a.ge();
        const if_t1 = a.beginIf();
        {
            a.getGlobal8(g_boot_stage);
            a.push(1);
            a.eq();
            const if_c1 = a.beginIf();
            {
                a.putGlobal8Imm(g_boot_stage, 2);
                emitBeep(&a, 587, 55, 1);
            }
            a.endIf(if_c1);
        }
        a.endIf(if_t1);

        a.getLocal(0);
        a.push(500);
        a.ge();
        const if_t2 = a.beginIf();
        {
            a.getGlobal8(g_boot_stage);
            a.push(2);
            a.eq();
            const if_c2 = a.beginIf();
            {
                a.putGlobal8Imm(g_boot_stage, 3);
                emitBeep(&a, 880, 90, 1);
            }
            a.endIf(if_c2);
        }
        a.endIf(if_t2);

        // Clear to crisp e-ink white with double ink border
        a.push(Col.white);
        a.sys(.gfx_clear);
        emitStrokeRect(&a, 8, 8, 344, 224, Col.black);
        emitStrokeRect(&a, 11, 11, 338, 218, Col.mid);

        // Inverted header banner
        emitRect(&a, 16, 16, 328, 34, Col.black);
        emitRect(&a, 22, 22, 6, 22, Col.teal);
        emitRect(&a, 30, 22, 6, 22, Col.amber);
        emitText(&a, 44, 21, "AeriesOS", Col.white, 2);
        emitText(&a, 146, 28, "Light Edition", Col.silver, 1);
        emitText(&a, 44, 39, "AVM-32 VIRTUAL MACHINE // ROM BIOS v1.4", Col.silver, 1);

        // Progressive POST lines
        emitText(&a, 22, 60, "[OK] CPU : AVM-32 STACK-RISC @ 12 MHz", Col.black, 1);

        a.getLocal(0);
        a.push(220);
        a.ge();
        const if_p1 = a.beginIf();
        {
            emitText(&a, 22, 74, "[OK] RAM : 64 KB SRAM + 4 KB NVRAM", Col.black, 1);
        }
        a.endIf(if_p1);

        a.getLocal(0);
        a.push(440);
        a.ge();
        const if_p2 = a.beginIf();
        {
            emitText(&a, 22, 88, "[OK] DSP : 360x240 E-INK (5-LVL RGB / 125 COL)", Col.black, 1);
        }
        a.endIf(if_p2);

        a.getLocal(0);
        a.push(660);
        a.ge();
        const if_p3 = a.beginIf();
        {
            emitText(&a, 22, 102, "[OK] AUD : PIEZO PSG + HW VOLUME ROCKER", Col.black, 1);
        }
        a.endIf(if_p3);

        // 5-Level (0%, 25%, 50%, 75%, 100%) E-Ink Calibration Bar
        emitStrokeRect(&a, 22, 118, 316, 62, Col.black);
        emitText(&a, 30, 124, "E-INK 5-LEVEL SPECTRUM: 0%  25%  50%  75% 100%", Col.dark, 1);

        a.push(0);
        a.setLocal(1);
        var w_lv = a.beginWhile();
        a.getLocal(1);
        a.push(5);
        a.lt();
        a.condWhile(&w_lv);
        {
            // Grayscale, Red, Green, Blue 5-step swatches
            // Gray: i * 31
            a.push(30);
            a.getLocal(1);
            a.push(18);
            a.mul();
            a.add();
            a.push(138);
            a.push(15);
            a.push(16);
            a.getLocal(1);
            a.push(31);
            a.mul();
            a.sys(.gfx_rect);

            // Red: i * 25
            a.push(132);
            a.getLocal(1);
            a.push(18);
            a.mul();
            a.add();
            a.push(138);
            a.push(15);
            a.push(16);
            a.getLocal(1);
            a.push(25);
            a.mul();
            a.sys(.gfx_rect);

            // Green: i * 5
            a.push(234);
            a.getLocal(1);
            a.push(18);
            a.mul();
            a.add();
            a.push(138);
            a.push(15);
            a.push(8);
            a.getLocal(1);
            a.push(5);
            a.mul();
            a.sys(.gfx_rect);

            // Blue: i
            a.push(234);
            a.getLocal(1);
            a.push(18);
            a.mul();
            a.add();
            a.push(147);
            a.push(15);
            a.push(7);
            a.getLocal(1);
            a.sys(.gfx_rect);

            a.getLocal(1);
            a.push(1);
            a.add();
            a.setLocal(1);
        }
        a.endWhile(w_lv);

        emitText(&a, 30, 160, "INK/GRAY", Col.dark, 1);
        emitText(&a, 132, 160, "RED 0..4", Col.dark, 1);
        emitText(&a, 234, 160, "GRN/BLU 0..4", Col.dark, 1);

        // Progress bar (x=22, y=192, w=316, h=14)
        emitStrokeRect(&a, 22, 192, 316, 14, Col.black);
        a.getLocal(0);
        a.push(312);
        a.mul();
        a.push(1250);
        a.div();
        a.setLocal(2);
        a.getLocal(2);
        a.push(312);
        a.gt();
        const if_clamp = a.beginIf();
        {
            a.push(312);
            a.setLocal(2);
        }
        a.endIf(if_clamp);

        a.push(24);
        a.push(194);
        a.getLocal(2);
        a.push(10);
        a.push(Col.black);
        a.sys(.gfx_rect);

        emitText(&a, 92, 212, "BOOTING KERNEL & APPS...", Col.dark, 1);

        // Finish boot at 1280ms (or click after 250ms)
        a.getLocal(0);
        a.push(1280);
        a.ge();
        a.getGlobal8(g_mclick);
        a.getLocal(0);
        a.push(250);
        a.gt();
        a.bitAnd();
        a.bitOr();
        const if_done = a.beginIf();
        {
            a.putGlobal8Imm(g_app, AppId.launcher);
            a.putGlobal8Imm(g_mclick, 0);
            a.push(1);
            a.sys(.eink_refresh);
        }
        a.endIf(if_done);

        a.ret();
    }

    // =========================================================================
    // Screen 1: AeriesOS Light Edition Home Launcher (3-up cards + pages)
    // Card grid: 3 columns × 2 rows, 108×72 cards with 8px gutters.
    // Page 0: Mancala, Relay, Notes, Specs, Bank, (reserved)
    // Page 1: Coming-soon slots for future apps
    // =========================================================================
    try a.defFn("app_launcher_frame", 0, 0);
    {
        emitDitherRect(&a, 0, 20, 360, 202, Col.white, Col.silver, 1);

        a.getGlobal8(g_launcher_page);
        a.push(0);
        a.eq();
        var if_p0 = a.beginIf();
        {
            emitText(&a, 10, 24, "APPS", Col.black, 1);
            emitLine(&a, 40, 27, 250, 27, Col.mid);
            emitText(&a, 260, 24, "PAGE 1/2", Col.dark, 1);

            // Row 1 — Mancala / Relay / Notes
            emitRoundRect(&a, 10, 36, 108, 72, 4, Col.white, Col.black);
            emitRect(&a, 12, 38, 104, 14, Col.black);
            emitText(&a, 16, 41, "MANCALA", Col.white, 1);
            emitRoundRect(&a, 16, 56, 40, 18, 3, Col.wood_light, Col.black);
            emitCircle(&a, 24, 65, 3, Col.teal, Col.black);
            emitCircle(&a, 36, 65, 3, Col.amber, Col.black);
            emitText(&a, 60, 58, "Kalah", Col.black, 1);
            emitText(&a, 60, 70, "vs AI", Col.dark, 1);
            emitRoundRect(&a, 16, 90, 96, 12, 2, Col.silver, Col.black);
            emitText(&a, 34, 93, "OPEN >", Col.black, 1);

            emitRoundRect(&a, 126, 36, 108, 72, 4, Col.white, Col.black);
            emitRect(&a, 128, 38, 104, 14, Col.dark);
            emitText(&a, 132, 41, "RELAY 5x5", Col.white, 1);
            emitRect(&a, 132, 56, 22, 22, Col.black);
            emitRect(&a, 134, 58, 5, 5, Col.teal);
            emitRect(&a, 141, 58, 5, 5, Col.amber);
            emitRect(&a, 134, 65, 5, 5, Col.white);
            emitRect(&a, 141, 65, 5, 5, Col.teal);
            emitText(&a, 160, 58, "Lights", Col.black, 1);
            emitText(&a, 160, 70, "Out", Col.dark, 1);
            emitRoundRect(&a, 132, 90, 96, 12, 2, Col.white, Col.black);
            emitText(&a, 150, 93, "OPEN >", Col.black, 1);

            emitRoundRect(&a, 242, 36, 108, 72, 4, Col.white, Col.black);
            emitRect(&a, 244, 38, 104, 14, Col.black);
            emitText(&a, 248, 41, "NOTES", Col.white, 1);
            emitRoundRect(&a, 250, 56, 22, 28, 2, Col.cream, Col.black);
            emitLine(&a, 254, 64, 268, 64, Col.black);
            emitLine(&a, 254, 70, 266, 70, Col.mid);
            emitText(&a, 278, 58, "4 Pads", Col.black, 1);
            emitText(&a, 278, 70, "NVRAM", Col.dark, 1);
            emitRoundRect(&a, 248, 90, 96, 12, 2, Col.white, Col.black);
            emitText(&a, 266, 93, "OPEN >", Col.black, 1);

            // Row 2 — Specs / Bank / Nav Map
            emitRoundRect(&a, 10, 116, 108, 72, 4, Col.white, Col.black);
            emitRect(&a, 12, 118, 104, 14, Col.dark);
            emitText(&a, 16, 121, "E-INK / VM", Col.white, 1);
            emitRect(&a, 16, 138, 8, 8, Col.black);
            emitRect(&a, 26, 138, 8, 8, Col.rust);
            emitRect(&a, 36, 138, 8, 8, Col.teal);
            emitText(&a, 50, 138, "125 col", Col.black, 1);
            emitText(&a, 50, 150, "CPU", Col.dark, 1);
            emitRoundRect(&a, 16, 170, 96, 12, 2, Col.white, Col.black);
            emitText(&a, 34, 173, "OPEN >", Col.black, 1);

            emitRoundRect(&a, 126, 116, 108, 72, 4, Col.white, Col.black);
            emitRect(&a, 128, 118, 104, 14, Col.teal);
            emitText(&a, 132, 121, "CREW BANK", Col.white, 1);
            emitText(&a, 132, 140, "Credits", Col.black, 1);
            emitText(&a, 132, 152, "PIN + Ledger", Col.dark, 1);
            emitRoundRect(&a, 132, 170, 96, 12, 2, Col.silver, Col.black);
            emitText(&a, 150, 173, "OPEN >", Col.black, 1);

            emitRoundRect(&a, 242, 116, 108, 72, 4, Col.white, Col.black);
            emitRect(&a, 244, 118, 104, 14, Col.cobalt);
            emitText(&a, 248, 121, "NAV MAP", Col.white, 1);
            emitRect(&a, 248, 136, 22, 24, Col.cream);
            emitLine(&a, 248, 148, 270, 148, Col.mid);
            emitLine(&a, 259, 136, 259, 160, Col.mid);
            emitCircle(&a, 255, 144, 2, Col.teal, Col.black);
            emitCircle(&a, 264, 153, 2, Col.amber, Col.black);
            emitText(&a, 274, 138, "Decks &", Col.black, 1);
            emitText(&a, 274, 150, "Quincy", Col.dark, 1);
            emitRoundRect(&a, 248, 170, 96, 12, 2, Col.silver, Col.black);
            emitText(&a, 266, 173, "OPEN >", Col.black, 1);
        }
        a.beginElse(&if_p0);
        {
            emitText(&a, 10, 24, "MORE APPS", Col.black, 1);
            emitLine(&a, 78, 27, 250, 27, Col.mid);
            emitText(&a, 260, 24, "PAGE 2/2", Col.dark, 1);

            emitRoundRect(&a, 10, 48, 340, 120, 5, Col.white, Col.black);
            emitText(&a, 70, 88, "Future utilities land here:", Col.dark, 1);
            emitText(&a, 70, 104, "Nav charts • Cargo manifest", Col.black, 1);
            emitText(&a, 70, 120, "Crew roster • Comms log", Col.black, 1);
            emitText(&a, 70, 144, "(Leave room — more soon)", Col.mid, 1);
        }
        a.endIf(if_p0);

        // Footer with page dots + cycle counter
        emitRect(&a, 0, 210, 360, 30, Col.white);
        emitRect(&a, 0, 210, 360, 1, Col.black);

        // < PREV   ● ○   NEXT >
        emitRoundRect(&a, 10, 216, 52, 16, 3, Col.white, Col.black);
        emitText(&a, 18, 220, "< PREV", Col.black, 1);
        emitRoundRect(&a, 298, 216, 52, 16, 3, Col.white, Col.black);
        emitText(&a, 306, 220, "NEXT >", Col.black, 1);

        a.getGlobal8(g_launcher_page);
        a.push(0);
        a.eq();
        var if_dot0 = a.beginIf();
        {
            emitCircle(&a, 168, 224, 4, Col.black, Col.black);
            emitCircle(&a, 188, 224, 4, Col.white, Col.black);
        }
        a.beginElse(&if_dot0);
        {
            emitCircle(&a, 168, 224, 4, Col.white, Col.black);
            emitCircle(&a, 188, 224, 4, Col.black, Col.black);
        }
        a.endIf(if_dot0);

        // Page nav clicks
        a.push(10);
        a.push(216);
        a.push(52);
        a.push(16);
        try a.call("clicked_rect");
        const c_prev = a.beginIf();
        {
            a.putGlobal8Imm(g_launcher_page, 0);
            a.putGlobal8Imm(g_mclick, 0);
            emitBeep(&a, 440, 18, 2);
        }
        a.endIf(c_prev);

        a.push(298);
        a.push(216);
        a.push(52);
        a.push(16);
        try a.call("clicked_rect");
        const c_next = a.beginIf();
        {
            a.putGlobal8Imm(g_launcher_page, 1);
            a.putGlobal8Imm(g_mclick, 0);
            emitBeep(&a, 520, 18, 2);
        }
        a.endIf(c_next);

        // App launches (page 0 only)
        a.getGlobal8(g_launcher_page);
        a.push(0);
        a.eq();
        const if_launch = a.beginIf();
        {
            a.push(10);
            a.push(36);
            a.push(108);
            a.push(72);
            try a.call("clicked_rect");
            const c1 = a.beginIf();
            {
                a.putGlobal8Imm(g_app, AppId.mancala);
                a.putGlobal8Imm(g_mclick, 0);
                a.push(0);
                a.sys(.eink_refresh);
                emitBeep(&a, 660, 35, 1);
            }
            a.endIf(c1);

            a.push(126);
            a.push(36);
            a.push(108);
            a.push(72);
            try a.call("clicked_rect");
            const c2 = a.beginIf();
            {
                a.putGlobal8Imm(g_app, AppId.relay);
                a.putGlobal8Imm(g_mclick, 0);
                a.push(0);
                a.sys(.eink_refresh);
                emitBeep(&a, 660, 35, 1);
            }
            a.endIf(c2);

            a.push(242);
            a.push(36);
            a.push(108);
            a.push(72);
            try a.call("clicked_rect");
            const c3 = a.beginIf();
            {
                try a.call("drain_keys");
                a.putGlobal8Imm(g_app, AppId.notes);
                a.putGlobal8Imm(g_mclick, 0);
                a.push(0);
                a.sys(.eink_refresh);
                emitBeep(&a, 660, 35, 1);
            }
            a.endIf(c3);

            a.push(10);
            a.push(116);
            a.push(108);
            a.push(72);
            try a.call("clicked_rect");
            const c4 = a.beginIf();
            {
                a.putGlobal8Imm(g_app, AppId.specs);
                a.putGlobal8Imm(g_mclick, 0);
                a.push(0);
                a.sys(.eink_refresh);
                emitBeep(&a, 660, 35, 1);
            }
            a.endIf(c4);

            a.push(126);
            a.push(116);
            a.push(108);
            a.push(72);
            try a.call("clicked_rect");
            const c5 = a.beginIf();
            {
                a.putGlobal8Imm(g_app, AppId.bank);
                a.putGlobal8Imm(g_mclick, 0);
                a.push(0);
                a.sys(.eink_refresh);
                emitBeep(&a, 660, 35, 1);
            }
            a.endIf(c5);

            a.push(242);
            a.push(116);
            a.push(108);
            a.push(72);
            try a.call("clicked_rect");
            const c6 = a.beginIf();
            {
                a.putGlobal8Imm(g_app, AppId.map);
                a.putGlobal8Imm(g_mclick, 0);
                a.push(0);
                a.sys(.eink_refresh);
                emitBeep(&a, 660, 35, 1);
            }
            a.endIf(c6);
        }
        a.endIf(if_launch);

        a.ret();
    }

    try a.defFn("app_bank_frame", 0, 0);
    {
        // Host paints the bank UI after this stub clears the content area.
        emitDitherRect(&a, 0, 20, 360, 202, Col.white, Col.silver, 1);
        a.ret();
    }

    try a.defFn("app_map_frame", 0, 0);
    {
        // Host paints the nav map UI after this stub clears the content area.
        emitDitherRect(&a, 0, 20, 360, 220, Col.white, Col.silver, 1);
        a.ret();
    }

    try a.defFn("drain_keys", 0, 1);
    {
        var wk = a.beginWhile();
        a.sys(.key_pop);
        a.push(0);
        a.ne();
        a.condWhile(&wk);
        {}
        a.endWhile(wk);
        a.ret();
    }

    // =========================================================================
    // Screen 2: Minigame #1 — MANCALA (Full Kalah Rules + Animated Sowing + AI)
    // =========================================================================
    try a.defFn("mancala_reset", 0, 1); // l0 = i
    {
        a.push(0);
        a.setLocal(0);
        var wp = a.beginWhile();
        a.getLocal(0);
        a.push(14);
        a.lt();
        a.condWhile(&wp);
        {
            a.push(g_pits);
            a.getLocal(0);
            a.add();
            // Stores at 6 and 13 start at 0; all 12 pits start with 4 stones
            a.getLocal(0);
            a.push(6);
            a.eq();
            a.getLocal(0);
            a.push(13);
            a.eq();
            a.bitOr();
            var if_st = a.beginIf();
            {
                a.push(0);
            }
            a.beginElse(&if_st);
            {
                a.push(4);
            }
            a.endIf(if_st);
            a.emitOp(.store8);

            a.getLocal(0);
            a.push(1);
            a.add();
            a.setLocal(0);
        }
        a.endWhile(wp);

        a.putGlobal8Imm(g_m_turn, 0);
        a.putGlobal8Imm(g_m_hand, 0);
        a.putGlobal8Imm(g_m_cur_pit, 0);
        a.putGlobal8Imm(g_m_status, 0);
        a.putGlobal8Imm(g_m_winner, 0);
        a.putGlobal32Imm(g_m_step_ms, 0);
        a.putGlobal32Imm(g_m_ai_ms, 0);
        a.ret();
    }

    // Start sowing from pit `p` (arg0)
    try a.defFn("mancala_start_pit", 1, 2); // arg0 = pit, l1 = count
    {
        a.push(g_pits);
        a.getLocal(0);
        a.add();
        a.emitOp(.load8);
        a.setLocal(1);

        a.getLocal(1);
        a.push(0);
        a.le();
        const if_empty = a.beginIf();
        {
            a.ret();
        }
        a.endIf(if_empty);

        // Clear picked pit
        a.push(g_pits);
        a.getLocal(0);
        a.add();
        a.push(0);
        a.emitOp(.store8);

        a.getLocal(1);
        a.setGlobal8(g_m_hand);
        a.getLocal(0);
        a.setGlobal8(g_m_cur_pit);
        a.getGlobal8(g_m_turn);
        a.setGlobal8(g_m_owner);
        a.putGlobal8Imm(g_m_status, 0);

        a.getGlobal32(MMIO.UPTIME_MS);
        a.push(75);
        a.add();
        a.setGlobal32(g_m_step_ms);

        emitBeep(&a, 340, 22, 2);
        a.ret();
    }

    // Check if either side's 6 pits are empty; if so, sweep remaining & finish game
    try a.defFn("mancala_check_end", 0, 3); // l0=i, l1=sum_s, l2=sum_n
    {
        a.push(0);
        a.setLocal(1);
        a.push(0);
        a.setLocal(2);

        a.push(0);
        a.setLocal(0);
        var ws = a.beginWhile();
        a.getLocal(0);
        a.push(6);
        a.lt();
        a.condWhile(&ws);
        {
            a.getLocal(1);
            a.push(g_pits);
            a.getLocal(0);
            a.add();
            a.emitOp(.load8);
            a.add();
            a.setLocal(1);

            a.getLocal(2);
            a.push(g_pits + 7);
            a.getLocal(0);
            a.add();
            a.emitOp(.load8);
            a.add();
            a.setLocal(2);

            a.getLocal(0);
            a.push(1);
            a.add();
            a.setLocal(0);
        }
        a.endWhile(ws);

        a.getLocal(1);
        a.push(0);
        a.eq();
        a.getLocal(2);
        a.push(0);
        a.eq();
        a.bitOr();
        const if_over = a.beginIf();
        {
            // Sweep south into pit 6, north into pit 13
            a.push(g_pits + 6);
            a.getGlobal8(g_pits + 6);
            a.getLocal(1);
            a.add();
            a.emitOp(.store8);

            a.push(g_pits + 13);
            a.getGlobal8(g_pits + 13);
            a.getLocal(2);
            a.add();
            a.emitOp(.store8);

            a.push(0);
            a.setLocal(0);
            var wc = a.beginWhile();
            a.getLocal(0);
            a.push(6);
            a.lt();
            a.condWhile(&wc);
            {
                a.push(g_pits);
                a.getLocal(0);
                a.add();
                a.push(0);
                a.emitOp(.store8);

                a.push(g_pits + 7);
                a.getLocal(0);
                a.add();
                a.push(0);
                a.emitOp(.store8);

                a.getLocal(0);
                a.push(1);
                a.add();
                a.setLocal(0);
            }
            a.endWhile(wc);

            a.putGlobal8Imm(g_m_status, 3);
            a.getGlobal8(g_pits + 6);
            a.getGlobal8(g_pits + 13);
            a.gt();
            var if_p1w = a.beginIf();
            {
                a.putGlobal8Imm(g_m_winner, 0);
                emitBeep(&a, 523, 60, 1);
                emitBeep(&a, 659, 60, 1);
                emitBeep(&a, 784, 110, 1);
            }
            a.beginElse(&if_p1w);
            {
                a.getGlobal8(g_pits + 13);
                a.getGlobal8(g_pits + 6);
                a.gt();
                var if_p2w = a.beginIf();
                {
                    a.putGlobal8Imm(g_m_winner, 1);
                    emitBeep(&a, 392, 80, 1);
                    emitBeep(&a, 294, 110, 1);
                }
                a.beginElse(&if_p2w);
                {
                    a.putGlobal8Imm(g_m_winner, 2);
                }
                a.endIf(if_p2w);
            }
            a.endIf(if_p1w);
        }
        a.endIf(if_over);
        a.ret();
    }

    // Advance one stone in the active sowing animation
    try a.defFn("mancala_step_sow", 0, 5); // l0=next_pit, l1=skip_store, l2=own_store, l3=opp_pit, l4=opp_cnt
    {
        a.getGlobal8(g_m_owner);
        a.push(0);
        a.eq();
        var if_o0 = a.beginIf();
        {
            a.push(13);
            a.setLocal(1);
            a.push(6);
            a.setLocal(2);
        }
        a.beginElse(&if_o0);
        {
            a.push(6);
            a.setLocal(1);
            a.push(13);
            a.setLocal(2);
        }
        a.endIf(if_o0);

        a.getGlobal8(g_m_cur_pit);
        a.push(1);
        a.add();
        a.push(14);
        a.mod();
        a.setLocal(0);

        a.getLocal(0);
        a.getLocal(1);
        a.eq();
        const if_skip = a.beginIf();
        {
            a.getLocal(0);
            a.push(1);
            a.add();
            a.push(14);
            a.mod();
            a.setLocal(0);
        }
        a.endIf(if_skip);

        // Drop 1 stone into next_pit
        a.push(g_pits);
        a.getLocal(0);
        a.add();
        a.push(g_pits);
        a.getLocal(0);
        a.add();
        a.emitOp(.load8);
        a.push(1);
        a.add();
        a.emitOp(.store8);

        a.getLocal(0);
        a.setGlobal8(g_m_cur_pit);

        a.getGlobal8(g_m_hand);
        a.push(1);
        a.sub();
        a.setGlobal8(g_m_hand);

        // Rising clack sound per stone
        a.push(400);
        a.getLocal(0);
        a.push(28);
        a.mul();
        a.add();
        a.push(20);
        a.push(2);
        a.sys(.audio_beep);

        // Did we just drop the final stone?
        a.getGlobal8(g_m_hand);
        a.push(0);
        a.eq();
        var if_last = a.beginIf();
        {
            // Rule 1: Landed in own store -> EXTRA TURN!
            a.getLocal(0);
            a.getLocal(2);
            a.eq();
            var if_extra = a.beginIf();
            {
                a.putGlobal8Imm(g_m_status, 1);
                emitBeep(&a, 660, 45, 1);
                emitBeep(&a, 880, 65, 1);
                // If AI got extra turn, schedule AI think timer
                a.getGlobal8(g_m_turn);
                a.push(1);
                a.eq();
                a.getGlobal8(g_m_2p);
                a.push(0);
                a.eq();
                a.bitAnd();
                const if_ai_again = a.beginIf();
                {
                    a.getGlobal32(MMIO.UPTIME_MS);
                    a.push(420);
                    a.add();
                    a.setGlobal32(g_m_ai_ms);
                }
                a.endIf(if_ai_again);
            }
            a.beginElse(&if_extra);
            {
                // Rule 2: Landed in an empty pit on own side (now has 1 stone) & opposite pit > 0 -> CAPTURE!
                a.push(g_pits);
                a.getLocal(0);
                a.add();
                a.emitOp(.load8);
                a.push(1);
                a.eq();
                const if_was_empty = a.beginIf();
                {
                    // Check if local0 is on owner's side
                    a.getGlobal8(g_m_owner);
                    a.push(0);
                    a.eq();
                    a.getLocal(0);
                    a.push(5);
                    a.le();
                    a.bitAnd();

                    a.getGlobal8(g_m_owner);
                    a.push(1);
                    a.eq();
                    a.getLocal(0);
                    a.push(7);
                    a.ge();
                    a.bitAnd();
                    a.getLocal(0);
                    a.push(12);
                    a.le();
                    a.bitAnd();

                    a.bitOr();
                    const if_own_side = a.beginIf();
                    {
                        a.push(12);
                        a.getLocal(0);
                        a.sub();
                        a.setLocal(3);

                        a.push(g_pits);
                        a.getLocal(3);
                        a.add();
                        a.emitOp(.load8);
                        a.setLocal(4);

                        a.getLocal(4);
                        a.push(0);
                        a.gt();
                        const if_opp_has = a.beginIf();
                        {
                            // Capture both!
                            a.push(g_pits);
                            a.getLocal(2);
                            a.add();
                            a.push(g_pits);
                            a.getLocal(2);
                            a.add();
                            a.emitOp(.load8);
                            a.getLocal(4);
                            a.add();
                            a.push(1);
                            a.add();
                            a.emitOp(.store8);

                            a.push(g_pits);
                            a.getLocal(0);
                            a.add();
                            a.push(0);
                            a.emitOp(.store8);

                            a.push(g_pits);
                            a.getLocal(3);
                            a.add();
                            a.push(0);
                            a.emitOp(.store8);

                            a.putGlobal8Imm(g_m_status, 2);
                            emitBeep(&a, 587, 45, 1);
                            emitBeep(&a, 784, 75, 1);
                        }
                        a.endIf(if_opp_has);
                    }
                    a.endIf(if_own_side);
                }
                a.endIf(if_was_empty);

                // Switch active turn
                a.push(1);
                a.getGlobal8(g_m_turn);
                a.sub();
                a.setGlobal8(g_m_turn);

                a.getGlobal8(g_m_turn);
                a.push(1);
                a.eq();
                a.getGlobal8(g_m_2p);
                a.push(0);
                a.eq();
                a.bitAnd();
                const if_ai_next = a.beginIf();
                {
                    a.getGlobal32(MMIO.UPTIME_MS);
                    a.push(420);
                    a.add();
                    a.setGlobal32(g_m_ai_ms);
                }
                a.endIf(if_ai_next);
            }
            a.endIf(if_extra);

            try a.call("mancala_check_end");
        }
        a.beginElse(&if_last);
        {
            a.getGlobal32(MMIO.UPTIME_MS);
            a.push(95);
            a.add();
            a.setGlobal32(g_m_step_ms);
        }
        a.endIf(if_last);
        a.ret();
    }

    // Smart Aeries AI move selector for North pits (7..12)
    try a.defFn("mancala_ai_pick", 0, 6); // l0=p, l1=cnt, l2=best_p, l3=best_score, l4=landing, l5=score
    {
        a.push(-1);
        a.setLocal(2);
        a.push(-100);
        a.setLocal(3);

        a.push(7);
        a.setLocal(0);
        var wp = a.beginWhile();
        a.getLocal(0);
        a.push(13);
        a.lt();
        a.condWhile(&wp);
        {
            a.push(g_pits);
            a.getLocal(0);
            a.add();
            a.emitOp(.load8);
            a.setLocal(1);

            a.getLocal(1);
            a.push(0);
            a.gt();
            const if_nonempty = a.beginIf();
            {
                a.getLocal(1);
                a.setLocal(5); // base score = stones moved

                // Approximate landing pit (modulo 13 skipping pit 6)
                a.getLocal(0);
                a.getLocal(1);
                a.push(13);
                a.mod();
                a.add();
                a.setLocal(4);
                a.getLocal(4);
                a.push(14);
                a.ge();
                const if_wrap = a.beginIf();
                {
                    // Wrapped past store 13 into 0..; skip pit 6 if >= 6
                    a.getLocal(4);
                    a.push(14);
                    a.sub();
                    a.setLocal(4);
                    a.getLocal(4);
                    a.push(6);
                    a.ge();
                    const if_sk = a.beginIf();
                    {
                        a.getLocal(4);
                        a.push(1);
                        a.add();
                        a.setLocal(4);
                    }
                    a.endIf(if_sk);
                }
                a.endIf(if_wrap);

                // Priority 1: Exact landing in AI store (13) -> Extra Turn (+100)!
                a.getLocal(4);
                a.push(13);
                a.eq();
                const if_ex = a.beginIf();
                {
                    a.getLocal(5);
                    a.push(100);
                    a.add();
                    a.setLocal(5);
                }
                a.endIf(if_ex);

                // Priority 2: Capture on own empty pit (7..12) when opposite (12-landing) has stones
                a.getLocal(4);
                a.push(7);
                a.ge();
                a.getLocal(4);
                a.push(12);
                a.le();
                a.bitAnd();
                const if_own = a.beginIf();
                {
                    a.push(g_pits);
                    a.getLocal(4);
                    a.add();
                    a.emitOp(.load8);
                    a.push(0);
                    a.eq();
                    const if_emp = a.beginIf();
                    {
                        a.getLocal(5);
                        a.push(g_pits + 12);
                        a.getLocal(4);
                        a.sub();
                        a.emitOp(.load8);
                        a.push(12);
                        a.mul();
                        a.add();
                        a.setLocal(5);
                    }
                    a.endIf(if_emp);
                }
                a.endIf(if_own);

                a.getLocal(5);
                a.getLocal(3);
                a.gt();
                const if_better = a.beginIf();
                {
                    a.getLocal(5);
                    a.setLocal(3);
                    a.getLocal(0);
                    a.setLocal(2);
                }
                a.endIf(if_better);
            }
            a.endIf(if_nonempty);

            a.getLocal(0);
            a.push(1);
            a.add();
            a.setLocal(0);
        }
        a.endWhile(wp);

        a.getLocal(2);
        a.push(7);
        a.ge();
        const if_valid = a.beginIf();
        {
            a.getLocal(2);
            try a.call("mancala_start_pit");
        }
        a.endIf(if_valid);
        a.ret();
    }

    // Draw clustered 5-level colored stones inside a Mancala pit/store:
    // args: (cx, cy, count, tall_store, seed)
    try a.defFn("draw_pit_stones", 5, 10); // l5=vis, l6=i, l7=sx, l8=sy, l9=col
    {
        a.getLocal(2);
        a.setLocal(5);
        a.getLocal(5);
        a.push(14);
        a.gt();
        const if_cap = a.beginIf();
        {
            a.push(14);
            a.setLocal(5);
        }
        a.endIf(if_cap);

        a.push(0);
        a.setLocal(6);
        var ws = a.beginWhile();
        a.getLocal(6);
        a.getLocal(5);
        a.lt();
        a.condWhile(&ws);
        {
            // Deterministic spiral/grid offset inside pit or tall store
            a.getLocal(3);
            var if_store = a.beginIf();
            {
                a.getLocal(0);
                a.getLocal(6);
                a.push(3);
                a.mod();
                a.push(1);
                a.sub();
                a.push(8);
                a.mul();
                a.add();
                a.setLocal(7);

                a.getLocal(1);
                a.push(32);
                a.sub();
                a.getLocal(6);
                a.push(3);
                a.div();
                a.push(15);
                a.mul();
                a.add();
                a.setLocal(8);
            }
            a.beginElse(&if_store);
            {
                a.getLocal(0);
                a.getLocal(6);
                a.push(3);
                a.mod();
                a.push(1);
                a.sub();
                a.push(8);
                a.mul();
                a.add();
                a.setLocal(7);

                a.getLocal(1);
                a.push(13);
                a.sub();
                a.getLocal(6);
                a.push(3);
                a.div();
                a.push(8);
                a.mul();
                a.add();
                a.setLocal(8);
            }
            a.endIf(if_store);

            // Pick 5-level semi-color mineral hue from stone_colors_ro
            a.push(stone_colors_ro);
            a.getLocal(6);
            a.getLocal(4);
            a.add();
            a.push(6);
            a.mod();
            a.add();
            a.emitOp(.load8);
            a.setLocal(9);

            a.getLocal(7);
            a.getLocal(8);
            a.push(3);
            a.getLocal(9);
            a.push(Col.black);
            a.sys(.gfx_circle);

            // Tiny 1px white specular highlight on each stone
            a.getLocal(7);
            a.push(1);
            a.sub();
            a.getLocal(8);
            a.push(1);
            a.sub();
            a.push(Col.white);
            a.sys(.gfx_pixel);

            a.getLocal(6);
            a.push(1);
            a.add();
            a.setLocal(6);
        }
        a.endWhile(ws);
        a.ret();
    }

    try a.defFn("app_mancala_frame", 0, 6); // l0=col, l1=px, l2=pit_n, l3=cnt, l4=key_ev, l5=uni
    {
        // Step active sowing animation or AI turn timer
        a.getGlobal8(g_m_hand);
        a.push(0);
        a.gt();
        var if_anim = a.beginIf();
        {
            a.getGlobal32(MMIO.UPTIME_MS);
            a.getGlobal32(g_m_step_ms);
            a.ge();
            const if_tick = a.beginIf();
            {
                try a.call("mancala_step_sow");
            }
            a.endIf(if_tick);
        }
        a.beginElse(&if_anim);
        {
            // If AI's turn in vs-AI mode and game not over
            a.getGlobal8(g_m_status);
            a.push(3);
            a.ne();
            a.getGlobal8(g_m_turn);
            a.push(1);
            a.eq();
            a.bitAnd();
            a.getGlobal8(g_m_2p);
            a.push(0);
            a.eq();
            a.bitAnd();
            const if_ai_turn = a.beginIf();
            {
                a.getGlobal32(MMIO.UPTIME_MS);
                a.getGlobal32(g_m_ai_ms);
                a.ge();
                const if_ai_ready = a.beginIf();
                {
                    try a.call("mancala_ai_pick");
                }
                a.endIf(if_ai_ready);
            }
            a.endIf(if_ai_turn);
        }
        a.endIf(if_anim);

        // Keyboard shortcuts 1..6 for South pits when idle on P1 turn
        a.sys(.key_pop);
        a.setLocal(4);
        a.getLocal(4);
        a.push(0);
        a.ne();
        const if_kev = a.beginIf();
        {
            a.getLocal(4);
            a.push(0xFFFF);
            a.bitAnd();
            a.setLocal(5);

            a.getGlobal8(g_m_hand);
            a.push(0);
            a.eq();
            a.getGlobal8(g_m_status);
            a.push(3);
            a.ne();
            a.bitAnd();
            a.getGlobal8(g_m_turn);
            a.push(0);
            a.eq();
            a.bitAnd();
            const if_p1_key = a.beginIf();
            {
                a.getLocal(5);
                a.push('1');
                a.ge();
                a.getLocal(5);
                a.push('6');
                a.le();
                a.bitAnd();
                const if_16 = a.beginIf();
                {
                    a.getLocal(5);
                    a.push('1');
                    a.sub();
                    try a.call("mancala_start_pit");
                }
                a.endIf(if_16);
            }
            a.endIf(if_p1_key);
        }
        a.endIf(if_kev);

        // Background: high-contrast B&W e-ink paper
        emitDitherRect(&a, 0, 20, 360, 220, Col.white, Col.silver, 1);
        emitRect(&a, 0, 20, 360, 24, Col.white);
        emitRect(&a, 0, 44, 360, 1, Col.black);

        // Turn / Status Banner (x = 10, y = 28)
        a.getGlobal8(g_m_status);
        a.push(3);
        a.eq();
        var if_go = a.beginIf();
        {
            a.getGlobal8(g_m_winner);
            a.push(0);
            a.eq();
            var if_w0 = a.beginIf();
            {
                emitText(&a, 10, 28, "GAME OVER: YOU WIN!", Col.jade, 1);
            }
            a.beginElse(&if_w0);
            {
                a.getGlobal8(g_m_winner);
                a.push(1);
                a.eq();
                var if_w1 = a.beginIf();
                {
                    emitText(&a, 10, 28, "GAME OVER: NORTH WINS!", Col.rust, 1);
                }
                a.beginElse(&if_w1);
                {
                    emitText(&a, 10, 28, "GAME OVER: DRAW GAME!", Col.black, 1);
                }
                a.endIf(if_w1);
            }
            a.endIf(if_w0);
        }
        a.beginElse(&if_go);
        {
            a.getGlobal8(g_m_hand);
            a.push(0);
            a.gt();
            var if_sowing = a.beginIf();
            {
                emitText(&a, 10, 28, "SOWING STONES... HAND:", Col.dark, 1);
                a.push(148);
                a.push(28);
                a.getGlobal8(g_m_hand);
                a.push(Col.teal);
                a.push(1);
                a.sys(.gfx_int);
            }
            a.beginElse(&if_sowing);
            {
                a.getGlobal8(g_m_status);
                a.push(1);
                a.eq();
                var if_ext = a.beginIf();
                {
                    emitText(&a, 10, 28, "EXTRA TURN! PICK AGAIN", Col.teal, 1);
                }
                a.beginElse(&if_ext);
                {
                    a.getGlobal8(g_m_turn);
                    a.push(0);
                    a.eq();
                    var if_t0 = a.beginIf();
                    {
                        emitText(&a, 10, 28, "YOUR TURN: SOUTH PITS (1-6)", Col.black, 1);
                    }
                    a.beginElse(&if_t0);
                    {
                        a.getGlobal8(g_m_2p);
                        var if_2p = a.beginIf();
                        {
                            emitText(&a, 10, 28, "P2 TURN: NORTH PITS", Col.cobalt, 1);
                        }
                        a.beginElse(&if_2p);
                        {
                            emitText(&a, 10, 28, "AERIES AI THINKING...", Col.rust, 1);
                        }
                        a.endIf(if_2p);
                    }
                    a.endIf(if_t0);
                }
                a.endIf(if_ext);
            }
            a.endIf(if_sowing);
        }
        a.endIf(if_go);

        // Mode toggle button [vs AI] / [2-PLR] (x=232, y=24, w=54, h=15)
        a.push(232);
        a.push(24);
        a.push(54);
        a.push(15);
        a.getGlobal8(g_m_2p);
        var if_lbl2p = a.beginIf();
        {
            a.pushStr("2-PLR");
        }
        a.beginElse(&if_lbl2p);
        {
            a.pushStr("vs AI");
        }
        a.endIf(if_lbl2p);
        a.push(12);
        a.push(Col.white);
        a.push(Col.black);
        try a.call("draw_btn");

        // [NEW] button (x=294, y=24, w=54, h=15)
        a.push(294);
        a.push(24);
        a.push(54);
        a.push(15);
        a.pushStr("RESET");
        a.push(12);
        a.push(Col.cream);
        a.push(Col.black);
        try a.call("draw_btn");

        // Mode & Reset clicks
        a.push(232);
        a.push(24);
        a.push(54);
        a.push(16);
        try a.call("clicked_rect");
        const if_clk_mode = a.beginIf();
        {
            a.push(1);
            a.getGlobal8(g_m_2p);
            a.sub();
            a.setGlobal8(g_m_2p);
            try a.call("mancala_reset");
            a.putGlobal8Imm(g_mclick, 0);
            emitBeep(&a, 520, 30, 1);
        }
        a.endIf(if_clk_mode);

        a.push(294);
        a.push(24);
        a.push(54);
        a.push(16);
        try a.call("clicked_rect");
        const if_clk_rst = a.beginIf();
        {
            try a.call("mancala_reset");
            a.putGlobal8Imm(g_mclick, 0);
            a.push(0);
            a.sys(.eink_refresh);
            emitBeep(&a, 480, 35, 1);
        }
        a.endIf(if_clk_rst);

        // Carved Mancala Board (x=12, y=50, w=336, h=158)
        emitRoundRect(&a, 15, 53, 336, 158, 10, Col.black, Col.black);
        emitRoundRect(&a, 12, 50, 336, 158, 10, Col.wood_light, Col.black);
        emitStrokeRect(&a, 16, 54, 328, 150, Col.wood_dark);

        // Left Store (Pit 13: AI / P2) x=22, y=62, w=40, h=134
        emitRoundRect(&a, 22, 62, 40, 134, 8, Col.cream, Col.black);
        emitText(&a, 30, 67, "OPP", Col.dark, 1);
        a.push(42);
        a.push(126);
        a.getGlobal8(g_pits + 13);
        a.push(1);
        a.push(13);
        try a.call("draw_pit_stones");
        a.push(34);
        a.push(184);
        a.getGlobal8(g_pits + 13);
        a.push(Col.black);
        a.push(1);
        a.sys(.gfx_int);

        // Right Store (Pit 6: YOU / P1) x=298, y=62, w=40, h=134
        emitRoundRect(&a, 298, 62, 40, 134, 8, Col.cream, Col.black);
        emitText(&a, 306, 67, "YOU", Col.dark, 1);
        a.push(318);
        a.push(126);
        a.getGlobal8(g_pits + 6);
        a.push(1);
        a.push(6);
        try a.call("draw_pit_stones");
        a.push(310);
        a.push(184);
        a.getGlobal8(g_pits + 6);
        a.push(Col.black);
        a.push(1);
        a.sys(.gfx_int);

        // 6 Columns of North (12 - col) & South (col) Pits
        a.push(0);
        a.setLocal(0);
        var wcol = a.beginWhile();
        a.getLocal(0);
        a.push(6);
        a.lt();
        a.condWhile(&wcol);
        {
            // px = 69 + col * 38
            a.push(69);
            a.getLocal(0);
            a.push(38);
            a.mul();
            a.add();
            a.setLocal(1);

            // --- North Pit: pit_n = 12 - col (y = 70..116) ---
            a.push(12);
            a.getLocal(0);
            a.sub();
            a.setLocal(2);

            a.push(g_pits);
            a.getLocal(2);
            a.add();
            a.emitOp(.load8);
            a.setLocal(3);

            // Highlight active pit during sowing
            a.getLocal(1);
            a.push(70);
            a.push(32);
            a.push(46);
            a.push(7);
            a.getGlobal8(g_m_hand);
            a.push(0);
            a.gt();
            a.getGlobal8(g_m_cur_pit);
            a.getLocal(2);
            a.eq();
            a.bitAnd();
            var if_nhi = a.beginIf();
            {
                a.push(Col.cyan_soft);
            }
            a.beginElse(&if_nhi);
            {
                a.push(Col.cream);
            }
            a.endIf(if_nhi);
            a.push(Col.black);
            a.sys(.gfx_round_rect);

            // North stone count above pit
            a.getLocal(1);
            a.push(12);
            a.add();
            a.push(59);
            a.getLocal(3);
            a.push(Col.white);
            a.push(1);
            a.sys(.gfx_int);

            // North stones
            a.getLocal(1);
            a.push(16);
            a.add();
            a.push(94);
            a.getLocal(3);
            a.push(0);
            a.getLocal(2);
            try a.call("draw_pit_stones");

            // North click in 2-Player mode when idle and turn == 1
            a.getGlobal8(g_m_hand);
            a.push(0);
            a.eq();
            a.getGlobal8(g_m_status);
            a.push(3);
            a.ne();
            a.bitAnd();
            a.getGlobal8(g_m_2p);
            a.push(1);
            a.eq();
            a.bitAnd();
            a.getGlobal8(g_m_turn);
            a.push(1);
            a.eq();
            a.bitAnd();
            const if_n_can = a.beginIf();
            {
                a.getLocal(1);
                a.push(70);
                a.push(32);
                a.push(46);
                try a.call("clicked_rect");
                const if_n_clk = a.beginIf();
                {
                    a.getLocal(2);
                    try a.call("mancala_start_pit");
                    a.putGlobal8Imm(g_mclick, 0);
                }
                a.endIf(if_n_clk);
            }
            a.endIf(if_n_can);

            // --- South Pit: pit = col (y = 132..178) ---
            a.push(g_pits);
            a.getLocal(0);
            a.add();
            a.emitOp(.load8);
            a.setLocal(3);

            a.getLocal(1);
            a.push(132);
            a.push(32);
            a.push(46);
            a.push(7);
            a.getGlobal8(g_m_hand);
            a.push(0);
            a.gt();
            a.getGlobal8(g_m_cur_pit);
            a.getLocal(0);
            a.eq();
            a.bitAnd();
            var if_shi = a.beginIf();
            {
                a.push(Col.cyan_soft);
            }
            a.beginElse(&if_shi);
            {
                a.push(Col.white);
            }
            a.endIf(if_shi);
            a.push(Col.black);
            a.sys(.gfx_round_rect);

            // South stones
            a.getLocal(1);
            a.push(16);
            a.add();
            a.push(156);
            a.getLocal(3);
            a.push(0);
            a.getLocal(0);
            try a.call("draw_pit_stones");

            // South stone count below pit
            a.getLocal(1);
            a.push(12);
            a.add();
            a.push(183);
            a.getLocal(3);
            a.push(Col.white);
            a.push(1);
            a.sys(.gfx_int);

            // South pit click when idle and turn == 0
            a.getGlobal8(g_m_hand);
            a.push(0);
            a.eq();
            a.getGlobal8(g_m_status);
            a.push(3);
            a.ne();
            a.bitAnd();
            a.getGlobal8(g_m_turn);
            a.push(0);
            a.eq();
            a.bitAnd();
            const if_s_can = a.beginIf();
            {
                a.getLocal(1);
                a.push(132);
                a.push(32);
                a.push(46);
                try a.call("clicked_rect");
                const if_s_clk = a.beginIf();
                {
                    a.getLocal(0);
                    try a.call("mancala_start_pit");
                    a.putGlobal8Imm(g_mclick, 0);
                }
                a.endIf(if_s_clk);
            }
            a.endIf(if_s_can);

            a.getLocal(0);
            a.push(1);
            a.add();
            a.setLocal(0);
        }
        a.endWhile(wcol);

        // Direction arrows in center divider
        emitText(&a, 108, 121, "<-- NORTH   |   SOUTH -->", Col.cream, 1);

        // Bottom rules & score bar
        emitRect(&a, 0, 218, 360, 22, Col.white);
        emitRect(&a, 0, 218, 360, 1, Col.black);
        emitText(&a, 12, 225, "LAST IN STORE = EXTRA TURN  |  EMPTY PIT = CAPTURE", Col.dark, 1);
        a.ret();
    }

    // =========================================================================
    // Screen 3: Minigame #2 — RELAY 5x5 (Lights-Out Logic Puzzle)
    // =========================================================================
    try a.defFn("relay_toggle_cross", 2, 3); // arg0=gx, arg1=gy, l2=idx
    {
        // Center
        a.getLocal(1);
        a.push(5);
        a.mul();
        a.getLocal(0);
        a.add();
        a.setLocal(2);

        a.push(g_relay_grid);
        a.getLocal(2);
        a.add();
        a.push(1);
        a.push(g_relay_grid);
        a.getLocal(2);
        a.add();
        a.emitOp(.load8);
        a.sub();
        a.emitOp(.store8);

        // Left
        a.getLocal(0);
        a.push(0);
        a.gt();
        const if_l = a.beginIf();
        {
            a.push(g_relay_grid);
            a.getLocal(2);
            a.push(1);
            a.sub();
            a.add();
            a.push(1);
            a.push(g_relay_grid);
            a.getLocal(2);
            a.push(1);
            a.sub();
            a.add();
            a.emitOp(.load8);
            a.sub();
            a.emitOp(.store8);
        }
        a.endIf(if_l);

        // Right
        a.getLocal(0);
        a.push(4);
        a.lt();
        const if_r = a.beginIf();
        {
            a.push(g_relay_grid);
            a.getLocal(2);
            a.push(1);
            a.add();
            a.add();
            a.push(1);
            a.push(g_relay_grid);
            a.getLocal(2);
            a.push(1);
            a.add();
            a.add();
            a.emitOp(.load8);
            a.sub();
            a.emitOp(.store8);
        }
        a.endIf(if_r);

        // Up
        a.getLocal(1);
        a.push(0);
        a.gt();
        const if_u = a.beginIf();
        {
            a.push(g_relay_grid);
            a.getLocal(2);
            a.push(5);
            a.sub();
            a.add();
            a.push(1);
            a.push(g_relay_grid);
            a.getLocal(2);
            a.push(5);
            a.sub();
            a.add();
            a.emitOp(.load8);
            a.sub();
            a.emitOp(.store8);
        }
        a.endIf(if_u);

        // Down
        a.getLocal(1);
        a.push(4);
        a.lt();
        const if_d = a.beginIf();
        {
            a.push(g_relay_grid);
            a.getLocal(2);
            a.push(5);
            a.add();
            a.add();
            a.push(1);
            a.push(g_relay_grid);
            a.getLocal(2);
            a.push(5);
            a.add();
            a.add();
            a.emitOp(.load8);
            a.sub();
            a.emitOp(.store8);
        }
        a.endIf(if_d);
        a.ret();
    }

    try a.defFn("relay_init_level", 0, 3); // l0=i, l1=steps, l2=rnd
    {
        a.push(g_relay_grid);
        a.push(0);
        a.push(25);
        a.sys(.mem_fill);
        a.putGlobal32Imm(g_relay_moves, 0);
        a.putGlobal8Imm(g_relay_won, 0);

        a.push(3);
        a.getGlobal32(g_relay_level);
        a.push(2);
        a.mul();
        a.add();
        a.setLocal(1);

        a.push(0);
        a.setLocal(0);
        var ws = a.beginWhile();
        a.getLocal(0);
        a.getLocal(1);
        a.lt();
        a.condWhile(&ws);
        {
            a.getGlobal32(MMIO.RNG);
            a.push(25);
            a.mod();
            a.setLocal(2);

            a.getLocal(2);
            a.push(5);
            a.mod();
            a.getLocal(2);
            a.push(5);
            a.div();
            try a.call("relay_toggle_cross");

            a.getLocal(0);
            a.push(1);
            a.add();
            a.setLocal(0);
        }
        a.endWhile(ws);
        a.ret();
    }

    try a.defFn("app_relay_frame", 0, 5); // l0=gy, l1=gx, l2=px, l3=py, l4=lit_cnt
    {
        try a.call("drain_keys");
        emitDitherRect(&a, 0, 20, 360, 220, Col.white, Col.silver, 1);

        // Left info panel (x=14, y=34, w=120, h=188)
        emitRoundRect(&a, 14, 34, 122, 188, 5, Col.white, Col.black);
        emitText(&a, 24, 44, "ORBITAL RELAY", Col.black, 1);
        emitText(&a, 24, 58, "Turn all 25", Col.dark, 1);
        emitText(&a, 24, 69, "cells OFF.", Col.dark, 1);

        emitText(&a, 24, 92, "LEVEL:", Col.black, 1);
        a.push(68);
        a.push(92);
        a.getGlobal32(g_relay_level);
        a.push(Col.teal);
        a.push(1);
        a.sys(.gfx_int);

        emitText(&a, 24, 108, "MOVES:", Col.black, 1);
        a.push(68);
        a.push(108);
        a.getGlobal32(g_relay_moves);
        a.push(Col.black);
        a.push(1);
        a.sys(.gfx_int);

        a.getGlobal8(g_relay_won);
        const if_won_txt = a.beginIf();
        {
            emitRoundRect(&a, 22, 126, 106, 22, 3, Col.mint_soft, Col.black);
            emitText(&a, 30, 134, "GRID CLEARED!", Col.black, 1);
        }
        a.endIf(if_won_txt);

        // [SCRAMBLE] & [NEXT LVL] buttons
        a.push(22);
        a.push(160);
        a.push(106);
        a.push(20);
        a.pushStr("SCRAMBLE");
        a.push(28);
        a.push(Col.cream);
        a.push(Col.black);
        try a.call("draw_btn");

        a.push(22);
        a.push(188);
        a.push(106);
        a.push(20);
        a.pushStr("NEXT LEVEL");
        a.push(22);
        a.push(Col.white);
        a.push(Col.black);
        try a.call("draw_btn");

        a.push(22);
        a.push(160);
        a.push(106);
        a.push(20);
        try a.call("clicked_rect");
        const if_scr = a.beginIf();
        {
            try a.call("relay_init_level");
            a.putGlobal8Imm(g_mclick, 0);
            emitBeep(&a, 480, 30, 1);
        }
        a.endIf(if_scr);

        a.push(22);
        a.push(188);
        a.push(106);
        a.push(20);
        try a.call("clicked_rect");
        const if_nxt = a.beginIf();
        {
            a.getGlobal32(g_relay_level);
            a.push(1);
            a.add();
            a.setGlobal32(g_relay_level);
            try a.call("relay_init_level");
            a.putGlobal8Imm(g_mclick, 0);
            emitBeep(&a, 620, 35, 1);
        }
        a.endIf(if_nxt);

        // 5x5 Relay Matrix Frame (x=152, y=34, w=190, h=188)
        emitRoundRect(&a, 152, 34, 192, 188, 6, Col.black, Col.black);

        a.push(0);
        a.setLocal(4);
        a.push(0);
        a.setLocal(0);
        var wy = a.beginWhile();
        a.getLocal(0);
        a.push(5);
        a.lt();
        a.condWhile(&wy);
        {
            a.push(0);
            a.setLocal(1);
            var wx = a.beginWhile();
            a.getLocal(1);
            a.push(5);
            a.lt();
            a.condWhile(&wx);
            {
                a.push(162);
                a.getLocal(1);
                a.push(35);
                a.mul();
                a.add();
                a.setLocal(2);

                a.push(43);
                a.getLocal(0);
                a.push(35);
                a.mul();
                a.add();
                a.setLocal(3);

                // Check click
                a.getLocal(2);
                a.getLocal(3);
                a.push(31);
                a.push(31);
                try a.call("clicked_rect");
                const if_cell_clk = a.beginIf();
                {
                    a.getLocal(1);
                    a.getLocal(0);
                    try a.call("relay_toggle_cross");
                    a.getGlobal32(g_relay_moves);
                    a.push(1);
                    a.add();
                    a.setGlobal32(g_relay_moves);
                    a.putGlobal8Imm(g_mclick, 0);
                    emitBeep(&a, 540, 22, 2);
                }
                a.endIf(if_cell_clk);

                // Draw cell
                a.push(g_relay_grid);
                a.getLocal(0);
                a.push(5);
                a.mul();
                a.getLocal(1);
                a.add();
                a.add();
                a.emitOp(.load8);
                var if_lit = a.beginIf();
                {
                    a.getLocal(4);
                    a.push(1);
                    a.add();
                    a.setLocal(4);

                    a.getLocal(2);
                    a.getLocal(3);
                    a.push(31);
                    a.push(31);
                    a.push(4);
                    a.push(Col.amber);
                    a.push(Col.white);
                    a.sys(.gfx_round_rect);

                    a.getLocal(2);
                    a.push(15);
                    a.add();
                    a.getLocal(3);
                    a.push(15);
                    a.add();
                    a.push(5);
                    a.push(Col.white);
                    a.push(Col.black);
                    a.sys(.gfx_circle);
                }
                a.beginElse(&if_lit);
                {
                    a.getLocal(2);
                    a.getLocal(3);
                    a.push(31);
                    a.push(31);
                    a.push(4);
                    a.push(Col.dark);
                    a.push(Col.mid);
                    a.sys(.gfx_round_rect);
                }
                a.endIf(if_lit);

                a.getLocal(1);
                a.push(1);
                a.add();
                a.setLocal(1);
            }
            a.endWhile(wx);

            a.getLocal(0);
            a.push(1);
            a.add();
            a.setLocal(0);
        }
        a.endWhile(wy);

        a.getLocal(4);
        a.push(0);
        a.eq();
        a.getGlobal8(g_relay_won);
        a.push(0);
        a.eq();
        a.bitAnd();
        const if_just_won = a.beginIf();
        {
            a.putGlobal8Imm(g_relay_won, 1);
            emitBeep(&a, 523, 55, 1);
            emitBeep(&a, 784, 95, 1);
        }
        a.endIf(if_just_won);

        a.ret();
    }

    // =========================================================================
    // Screen 4: MINI NOTES (4 Persistent NVRAM Notes + Keyboard + Color Tags)
    // =========================================================================
    try a.defFn("notes_save_nvram", 0, 0);
    {
        a.push(g_nv_header);
        a.push(0);
        a.push(16);
        a.sys(.nvram_write);

        a.push(g_notes_buf);
        a.push(16);
        a.push(NOTE_SLOT_SIZE * 4);
        a.sys(.nvram_write);
        a.ret();
    }

    try a.defFn("notes_set_str", 3, 4); // arg0=slot, arg1=tag, arg2=ro_str_addr, l3=len
    {
        // Compute length of ro_str_addr
        a.push(0);
        a.setLocal(3);
        var wl = a.beginWhile();
        a.getLocal(2);
        a.getLocal(3);
        a.add();
        a.emitOp(.load8);
        a.push(0);
        a.ne();
        a.condWhile(&wl);
        {
            a.getLocal(3);
            a.push(1);
            a.add();
            a.setLocal(3);
        }
        a.endWhile(wl);

        // Write tag & len into slot
        a.push(g_notes_buf);
        a.getLocal(0);
        a.push(NOTE_SLOT_SIZE);
        a.mul();
        a.add();
        a.getLocal(1);
        a.emitOp(.store8);

        a.push(g_notes_buf + 1);
        a.getLocal(0);
        a.push(NOTE_SLOT_SIZE);
        a.mul();
        a.add();
        a.getLocal(3);
        a.emitOp(.store8);

        // Copy string bytes + null terminator
        a.push(g_notes_buf + 2);
        a.getLocal(0);
        a.push(NOTE_SLOT_SIZE);
        a.mul();
        a.add();
        a.getLocal(2);
        a.getLocal(3);
        a.push(1);
        a.add();
        a.sys(.mem_copy);
        a.ret();
    }

    try a.defFn("notes_init_nvram", 0, 0);
    {
        // Read header + 4 note slots from persistent NVRAM
        a.push(g_nv_header);
        a.push(0);
        a.push(16);
        a.sys(.nvram_read);

        a.getGlobal32(g_nv_header);
        a.push(NVRAM_MAGIC);
        a.eq();
        var if_valid = a.beginIf();
        {
            a.push(g_notes_buf);
            a.push(16);
            a.push(NOTE_SLOT_SIZE * 4);
            a.sys(.nvram_read);
        }
        a.beginElse(&if_valid);
        {
            // Seed fresh NVRAM with starter orbital notes
            a.putGlobal32Imm(g_nv_header, NVRAM_MAGIC);
            a.putGlobal8Imm(g_nv_header + 4, 0);
            a.push(g_notes_buf);
            a.push(0);
            a.push(NOTE_SLOT_SIZE * 4);
            a.sys(.mem_fill);

            a.push(0);
            a.push(1);
            a.push(default_note_0);
            try a.call("notes_set_str");

            a.push(1);
            a.push(3);
            a.push(default_note_1);
            try a.call("notes_set_str");

            a.putGlobal8Imm(g_notes_buf + NOTE_SLOT_SIZE * 2, 2);
            a.putGlobal8Imm(g_notes_buf + NOTE_SLOT_SIZE * 3, 4);
            try a.call("notes_save_nvram");
        }
        a.endIf(if_valid);
        a.ret();
    }

    // Append single ASCII char (arg0) to active note and sync NVRAM
    try a.defFn("notes_append_char", 1, 3); // arg0=ch, l1=base, l2=len
    {
        a.push(g_notes_buf);
        a.getGlobal8(g_nv_header + 4);
        a.push(NOTE_SLOT_SIZE);
        a.mul();
        a.add();
        a.setLocal(1);

        a.getLocal(1);
        a.push(1);
        a.add();
        a.emitOp(.load8);
        a.setLocal(2);

        a.getLocal(2);
        a.push(NOTE_MAX_CHARS);
        a.lt();
        const if_room = a.beginIf();
        {
            a.getLocal(1);
            a.push(2);
            a.add();
            a.getLocal(2);
            a.add();
            a.getLocal(0);
            a.emitOp(.store8);

            a.getLocal(1);
            a.push(3);
            a.add();
            a.getLocal(2);
            a.add();
            a.push(0);
            a.emitOp(.store8);

            a.getLocal(1);
            a.push(1);
            a.add();
            a.getLocal(2);
            a.push(1);
            a.add();
            a.emitOp(.store8);

            try a.call("notes_save_nvram");
            emitBeep(&a, 760, 12, 2);
        }
        a.endIf(if_room);
        a.ret();
    }

    try a.defFn("notes_backspace", 0, 2); // l0=base, l1=len
    {
        a.push(g_notes_buf);
        a.getGlobal8(g_nv_header + 4);
        a.push(NOTE_SLOT_SIZE);
        a.mul();
        a.add();
        a.setLocal(0);

        a.getLocal(0);
        a.push(1);
        a.add();
        a.emitOp(.load8);
        a.setLocal(1);

        a.getLocal(1);
        a.push(0);
        a.gt();
        const if_has = a.beginIf();
        {
            a.getLocal(1);
            a.push(1);
            a.sub();
            a.setLocal(1);

            a.getLocal(0);
            a.push(1);
            a.add();
            a.getLocal(1);
            a.emitOp(.store8);

            a.getLocal(0);
            a.push(2);
            a.add();
            a.getLocal(1);
            a.add();
            a.push(0);
            a.emitOp(.store8);

            try a.call("notes_save_nvram");
            emitBeep(&a, 420, 14, 2);
        }
        a.endIf(if_has);
        a.ret();
    }

    try a.defFn("app_notes_frame", 0, 7); // l0=active, l1=base, l2=tag_col, l3=i, l4=ev, l5=kcode, l6=uni
    {
        // Drain & process all typed keys in hardware keyboard FIFO
        var wk = a.beginWhile();
        a.sys(.key_pop);
        a.setLocal(4);
        a.getLocal(4);
        a.push(0);
        a.ne();
        a.condWhile(&wk);
        {
            a.getLocal(4);
            a.push(16);
            a.shr();
            a.setLocal(5);

            a.getLocal(4);
            a.push(0xFFFF);
            a.bitAnd();
            a.setLocal(6);

            // Key.backspace == 5
            a.getLocal(5);
            a.push(5);
            a.eq();
            var if_bs = a.beginIf();
            {
                try a.call("notes_backspace");
            }
            a.beginElse(&if_bs);
            {
                // Key.enter == 3
                a.getLocal(5);
                a.push(3);
                a.eq();
                var if_ent = a.beginIf();
                {
                    a.push('\n');
                    try a.call("notes_append_char");
                }
                a.beginElse(&if_ent);
                {
                    // Printable ASCII 0x20..0x7E
                    a.getLocal(6);
                    a.push(0x20);
                    a.ge();
                    a.getLocal(6);
                    a.push(0x7E);
                    a.le();
                    a.bitAnd();
                    const if_pr = a.beginIf();
                    {
                        a.getLocal(6);
                        try a.call("notes_append_char");
                    }
                    a.endIf(if_pr);
                }
                a.endIf(if_ent);
            }
            a.endIf(if_bs);
        }
        a.endWhile(wk);

        a.getGlobal8(g_nv_header + 4);
        a.setLocal(0);
        a.push(g_notes_buf);
        a.getLocal(0);
        a.push(NOTE_SLOT_SIZE);
        a.mul();
        a.add();
        a.setLocal(1);

        // Lookup 5-level RGB tint for active note's color tag
        a.push(note_tag_colors_ro);
        a.getLocal(1);
        a.emitOp(.load8);
        a.push(5);
        a.mod();
        a.add();
        a.emitOp(.load8);
        a.setLocal(2);

        emitDitherRect(&a, 0, 20, 360, 220, Col.white, Col.silver, 1);

        // Left Sidebar: 4 Note Slots (x=8, y=26 + i*32, w=70, h=28)
        a.push(0);
        a.setLocal(3);
        var wn = a.beginWhile();
        a.getLocal(3);
        a.push(4);
        a.lt();
        a.condWhile(&wn);
        {
            a.push(8);
            a.push(26);
            a.getLocal(3);
            a.push(32);
            a.mul();
            a.add();
            a.push(70);
            a.push(28);
            a.push(4);
            a.getLocal(3);
            a.getLocal(0);
            a.eq();
            var if_sel = a.beginIf();
            {
                a.push(Col.black);
            }
            a.beginElse(&if_sel);
            {
                a.push(Col.white);
            }
            a.endIf(if_sel);
            a.push(Col.black);
            a.sys(.gfx_round_rect);

            // Swatch dot on tab
            a.push(14);
            a.push(34);
            a.getLocal(3);
            a.push(32);
            a.mul();
            a.add();
            a.push(8);
            a.push(12);
            a.push(note_tag_colors_ro);
            a.push(g_notes_buf);
            a.getLocal(3);
            a.push(NOTE_SLOT_SIZE);
            a.mul();
            a.add();
            a.emitOp(.load8);
            a.push(5);
            a.mod();
            a.add();
            a.emitOp(.load8);
            a.sys(.gfx_rect);

            a.push(28);
            a.push(36);
            a.getLocal(3);
            a.push(32);
            a.mul();
            a.add();
            a.pushStr("NOTE");
            a.push(8);
            a.getLocal(3);
            a.getLocal(0);
            a.eq();
            var if_stxt = a.beginIf();
            {
                a.push(Col.white);
            }
            a.beginElse(&if_stxt);
            {
                a.push(Col.black);
            }
            a.endIf(if_stxt);
            a.push(1);
            a.sys(.gfx_text);

            a.push(58);
            a.push(36);
            a.getLocal(3);
            a.push(32);
            a.mul();
            a.add();
            a.getLocal(3);
            a.push(1);
            a.add();
            a.getLocal(3);
            a.getLocal(0);
            a.eq();
            var if_snum = a.beginIf();
            {
                a.push(Col.amber);
            }
            a.beginElse(&if_snum);
            {
                a.push(Col.dark);
            }
            a.endIf(if_snum);
            a.push(1);
            a.sys(.gfx_int);

            // Tab click
            a.push(8);
            a.push(26);
            a.getLocal(3);
            a.push(32);
            a.mul();
            a.add();
            a.push(70);
            a.push(28);
            try a.call("clicked_rect");
            const if_tab_clk = a.beginIf();
            {
                a.getLocal(3);
                a.setGlobal8(g_nv_header + 4);
                try a.call("notes_save_nvram");
                a.putGlobal8Imm(g_mclick, 0);
                emitBeep(&a, 580, 22, 1);
            }
            a.endIf(if_tab_clk);

            a.getLocal(3);
            a.push(1);
            a.add();
            a.setLocal(3);
        }
        a.endWhile(wn);

        // 5-Level Color Tag Swatches (x = 8 + i*14, y = 162, 12x14)
        emitText(&a, 8, 153, "5-LVL TAG:", Col.dark, 1);
        a.push(0);
        a.setLocal(3);
        var wc = a.beginWhile();
        a.getLocal(3);
        a.push(5);
        a.lt();
        a.condWhile(&wc);
        {
            a.push(8);
            a.getLocal(3);
            a.push(14);
            a.mul();
            a.add();
            a.push(163);
            a.push(12);
            a.push(14);
            a.push(note_tag_colors_ro);
            a.getLocal(3);
            a.add();
            a.emitOp(.load8);
            a.sys(.gfx_rect);

            a.push(8);
            a.getLocal(3);
            a.push(14);
            a.mul();
            a.add();
            a.push(163);
            a.push(12);
            a.push(14);
            a.push(Col.black);
            a.sys(.gfx_stroke_rect);

            a.push(8);
            a.getLocal(3);
            a.push(14);
            a.mul();
            a.add();
            a.push(163);
            a.push(12);
            a.push(14);
            try a.call("clicked_rect");
            const if_sw_clk = a.beginIf();
            {
                a.getLocal(1);
                a.getLocal(3);
                a.emitOp(.store8);
                try a.call("notes_save_nvram");
                a.putGlobal8Imm(g_mclick, 0);
                emitBeep(&a, 640, 20, 1);
            }
            a.endIf(if_sw_clk);

            a.getLocal(3);
            a.push(1);
            a.add();
            a.setLocal(3);
        }
        a.endWhile(wc);

        // [CLEAR] button on sidebar (x=8, y=184, w=70, h=20)
        a.push(8);
        a.push(184);
        a.push(70);
        a.push(20);
        a.pushStr("CLEAR");
        a.push(20);
        a.push(Col.white);
        a.push(Col.rust);
        try a.call("draw_btn");

        a.push(8);
        a.push(184);
        a.push(70);
        a.push(20);
        try a.call("clicked_rect");
        const if_clr_clk = a.beginIf();
        {
            a.getLocal(1);
            a.push(1);
            a.add();
            a.push(0);
            a.emitOp(.store8);

            a.getLocal(1);
            a.push(2);
            a.add();
            a.push(0);
            a.emitOp(.store8);

            try a.call("notes_save_nvram");
            a.putGlobal8Imm(g_mclick, 0);
            a.push(0);
            a.sys(.eink_refresh);
            emitBeep(&a, 340, 35, 1);
        }
        a.endIf(if_clr_clk);

        // Main Ruled E-Ink Note Sheet (x=84, y=26, w=268, h=178)
        emitRoundRect(&a, 86, 28, 268, 178, 4, Col.black, Col.black);
        emitRoundRect(&a, 84, 26, 268, 178, 4, Col.white, Col.black);

        // Tinted note header strip
        a.push(85);
        a.push(27);
        a.push(266);
        a.push(16);
        a.getLocal(2);
        a.sys(.gfx_rect);
        emitLine(&a, 85, 43, 350, 43, Col.black);

        emitText(&a, 92, 32, "NVRAM SAVED  |  CHARS:", Col.black, 1);
        a.push(230);
        a.push(32);
        a.getLocal(1);
        a.push(1);
        a.add();
        a.emitOp(.load8);
        a.push(Col.black);
        a.push(1);
        a.sys(.gfx_int);
        emitText(&a, 250, 32, "/220", Col.dark, 1);

        // Faint ruled notebook lines
        a.push(0);
        a.setLocal(3);
        var wrl = a.beginWhile();
        a.getLocal(3);
        a.push(11);
        a.lt();
        a.condWhile(&wrl);
        {
            a.push(90);
            a.push(58);
            a.getLocal(3);
            a.push(13);
            a.mul();
            a.add();
            a.push(344);
            a.push(58);
            a.getLocal(3);
            a.push(13);
            a.mul();
            a.add();
            a.push(Col.silver);
            a.sys(.gfx_line);

            a.getLocal(3);
            a.push(1);
            a.add();
            a.setLocal(3);
        }
        a.endWhile(wrl);

        // Wrapped Note Body + Blinking E-Ink Block Cursor
        a.push(92);
        a.push(49);
        a.push(41); // max_cols
        a.push(11); // max_rows
        a.push(13); // line_h
        a.getLocal(1);
        a.push(2);
        a.add();
        a.push(NOTE_MAX_CHARS);
        a.push(Col.black);
        // Blink cursor every 500ms
        a.getGlobal32(MMIO.UPTIME_MS);
        a.push(500);
        a.div();
        a.push(1);
        a.bitAnd();
        a.push(0);
        a.eq();
        a.push(Col.teal);
        a.sys(.gfx_text_wrapped);

        // Bottom Quick-Key Bar (clickable with mouse OR type on keyboard!)
        a.push(8);
        a.push(213);
        a.push(52);
        a.push(18);
        a.pushStr("SPACE");
        a.push(11);
        a.push(Col.white);
        a.push(Col.black);
        try a.call("draw_btn");

        a.push(66);
        a.push(213);
        a.push(52);
        a.push(18);
        a.pushStr("ENTER");
        a.push(11);
        a.push(Col.white);
        a.push(Col.black);
        try a.call("draw_btn");

        a.push(124);
        a.push(213);
        a.push(52);
        a.push(18);
        a.pushStr("BKSP");
        a.push(14);
        a.push(Col.white);
        a.push(Col.black);
        try a.call("draw_btn");

        a.push(182);
        a.push(213);
        a.push(58);
        a.push(18);
        a.pushStr("- ITEM");
        a.push(11);
        a.push(Col.cream);
        a.push(Col.black);
        try a.call("draw_btn");

        emitText(&a, 248, 219, "TYPE KEYBOARD", Col.dark, 1);

        // Quick-key clicks
        a.push(8);
        a.push(213);
        a.push(52);
        a.push(18);
        try a.call("clicked_rect");
        const if_qk_sp = a.beginIf();
        {
            a.push(' ');
            try a.call("notes_append_char");
            a.putGlobal8Imm(g_mclick, 0);
        }
        a.endIf(if_qk_sp);

        a.push(66);
        a.push(213);
        a.push(52);
        a.push(18);
        try a.call("clicked_rect");
        const if_qk_en = a.beginIf();
        {
            a.push('\n');
            try a.call("notes_append_char");
            a.putGlobal8Imm(g_mclick, 0);
        }
        a.endIf(if_qk_en);

        a.push(124);
        a.push(213);
        a.push(52);
        a.push(18);
        try a.call("clicked_rect");
        const if_qk_bs = a.beginIf();
        {
            try a.call("notes_backspace");
            a.putGlobal8Imm(g_mclick, 0);
        }
        a.endIf(if_qk_bs);

        a.push(182);
        a.push(213);
        a.push(58);
        a.push(18);
        try a.call("clicked_rect");
        const if_qk_bl = a.beginIf();
        {
            a.push('\n');
            try a.call("notes_append_char");
            a.push('-');
            try a.call("notes_append_char");
            a.push(' ');
            try a.call("notes_append_char");
            a.putGlobal8Imm(g_mclick, 0);
        }
        a.endIf(if_qk_bl);

        a.ret();
    }

    // =========================================================================
    // Screen 5: 5-Level RGB Spectrum Cube (5x5x5 = 125 Colors) & Live VM Status
    // =========================================================================
    try a.defFn("app_specs_frame", 0, 4); // l0=r, l1=g, l2=b, l3=bx
    {
        try a.call("drain_keys");
        a.push(Col.white);
        a.sys(.gfx_clear);

        emitText(&a, 14, 28, "E-INK 5-LEVEL RGB CUBE (5x5x5 = 125 COLORS)", Col.black, 1);
        emitText(&a, 14, 40, "CHANNEL LEVELS: 0%  25%  50%  75%  100% (1/4 STEP)", Col.dark, 1);

        // Draw 5 slices (R = 0..4), each slice is a 5x5 GxB grid
        a.push(0);
        a.setLocal(0);
        var wr = a.beginWhile();
        a.getLocal(0);
        a.push(5);
        a.lt();
        a.condWhile(&wr);
        {
            a.push(14);
            a.getLocal(0);
            a.push(68);
            a.mul();
            a.add();
            a.setLocal(3);

            a.getLocal(3);
            a.push(56);
            a.pushStr("R=");
            a.push(4);
            a.push(Col.black);
            a.push(1);
            a.sys(.gfx_text);

            a.getLocal(3);
            a.push(14);
            a.add();
            a.push(56);
            a.getLocal(0);
            a.push(25);
            a.mul();
            a.push(Col.black);
            a.push(1);
            a.sys(.gfx_int);

            a.getLocal(3);
            a.push(66);
            a.push(60);
            a.push(60);
            a.push(Col.black);
            a.sys(.gfx_stroke_rect);

            a.push(0);
            a.setLocal(1);
            var wg = a.beginWhile();
            a.getLocal(1);
            a.push(5);
            a.lt();
            a.condWhile(&wg);
            {
                a.push(0);
                a.setLocal(2);
                var wb = a.beginWhile();
                a.getLocal(2);
                a.push(5);
                a.lt();
                a.condWhile(&wb);
                {
                    a.getLocal(3);
                    a.push(2);
                    a.add();
                    a.getLocal(2);
                    a.push(11);
                    a.mul();
                    a.add();

                    a.push(68);
                    a.getLocal(1);
                    a.push(11);
                    a.mul();
                    a.add();

                    a.push(11);
                    a.push(11);

                    // color = r*25 + g*5 + b
                    a.getLocal(0);
                    a.push(25);
                    a.mul();
                    a.getLocal(1);
                    a.push(5);
                    a.mul();
                    a.add();
                    a.getLocal(2);
                    a.add();
                    a.sys(.gfx_rect);

                    a.getLocal(2);
                    a.push(1);
                    a.add();
                    a.setLocal(2);
                }
                a.endWhile(wb);

                a.getLocal(1);
                a.push(1);
                a.add();
                a.setLocal(1);
            }
            a.endWhile(wg);

            a.getLocal(0);
            a.push(1);
            a.add();
            a.setLocal(0);
        }
        a.endWhile(wr);

        // Live Virtual Machine Telemetry Card
        emitRoundRect(&a, 14, 136, 332, 92, 5, Col.cream, Col.black);
        emitText(&a, 24, 145, "AERIES-32 VIRTUAL MACHINE TELEMETRY", Col.black, 1);
        emitLine(&a, 24, 156, 336, 156, Col.mid);

        emitText(&a, 24, 164, "OS      : AeriesOS Light Edition", Col.black, 1);
        emitText(&a, 24, 177, "MEMORY  : 64 KB RAM / 32 KB ROM / 4 KB NVRAM", Col.dark, 1);

        emitText(&a, 24, 190, "CYCLES  :", Col.dark, 1);
        a.push(84);
        a.push(190);
        a.getGlobal32(MMIO.CYCLES);
        a.push(Col.teal);
        a.push(1);
        a.sys(.gfx_int);

        emitText(&a, 186, 190, "UPTIME MS:", Col.dark, 1);
        a.push(252);
        a.push(190);
        a.getGlobal32(MMIO.UPTIME_MS);
        a.push(Col.black);
        a.push(1);
        a.sys(.gfx_int);

        emitText(&a, 24, 204, "FRAMES  :", Col.dark, 1);
        a.push(84);
        a.push(204);
        a.getGlobal32(MMIO.FRAME_NUM);
        a.push(Col.black);
        a.push(1);
        a.sys(.gfx_int);

        emitText(&a, 186, 204, "HW VOLUME:", Col.dark, 1);
        a.push(252);
        a.push(204);
        a.getGlobal8(MMIO.VOLUME);
        a.push(Col.black);
        a.push(1);
        a.sys(.gfx_int);
        emitText(&a, 274, 204, "%", Col.dark, 1);

        a.ret();
    }

    const rom_bytes = try a.linkAndAllocRom();
    return .{
        .bytes = rom_bytes,
        .syms = .{
            .g_app = g_app,
            .g_launcher_page = g_launcher_page,
            .g_pits = g_pits,
            .g_mancala_turn = g_m_turn,
            .g_mancala_hand = g_m_hand,
            .g_mancala_2p = g_m_2p,
            .g_mancala_status = g_m_status,
            .g_active_note = g_nv_header + 4,
            .g_notes_buf = g_notes_buf,
        },
    };
}

fn emitRect(a: *Asm, x: i32, y: i32, w: i32, h: i32, col: u8) void {
    a.push(x);
    a.push(y);
    a.push(w);
    a.push(h);
    a.push(col);
    a.sys(.gfx_rect);
}

fn emitDitherRect(a: *Asm, x: i32, y: i32, w: i32, h: i32, ca: u8, cb: u8, pat: u8) void {
    a.push(x);
    a.push(y);
    a.push(w);
    a.push(h);
    a.push(ca);
    a.push(cb);
    a.push(pat);
    a.sys(.gfx_dither_rect);
}

fn emitStrokeRect(a: *Asm, x: i32, y: i32, w: i32, h: i32, col: u8) void {
    a.push(x);
    a.push(y);
    a.push(w);
    a.push(h);
    a.push(col);
    a.sys(.gfx_stroke_rect);
}

fn emitRoundRect(a: *Asm, x: i32, y: i32, w: i32, h: i32, r: i32, fill: u8, bdr: u8) void {
    a.push(x);
    a.push(y);
    a.push(w);
    a.push(h);
    a.push(r);
    a.push(fill);
    a.push(bdr);
    a.sys(.gfx_round_rect);
}

fn emitCircle(a: *Asm, cx: i32, cy: i32, r: i32, fill: u8, bdr: u8) void {
    a.push(cx);
    a.push(cy);
    a.push(r);
    a.push(fill);
    a.push(bdr);
    a.sys(.gfx_circle);
}

fn emitLine(a: *Asm, x0: i32, y0: i32, x1: i32, y1: i32, col: u8) void {
    a.push(x0);
    a.push(y0);
    a.push(x1);
    a.push(y1);
    a.push(col);
    a.sys(.gfx_line);
}

fn emitText(a: *Asm, x: i32, y: i32, lit: []const u8, col: u8, scale: i32) void {
    a.push(x);
    a.push(y);
    a.pushStr(lit);
    a.push(@intCast(lit.len + 1));
    a.push(col);
    a.push(scale);
    a.sys(.gfx_text);
}

fn emitBeep(a: *Asm, freq: i32, dur_ms: i32, wave: i32) void {
    a.push(freq);
    a.push(dur_ms);
    a.push(wave);
    a.sys(.audio_beep);
}

const std = @import("std");
const eink = @import("eink.zig");
const EinkDisplay = eink.EinkDisplay;
const audio = @import("../platform/audio.zig");

pub const RAM_SIZE: usize = 65536;
pub const ROM_MAX_SIZE: usize = 0x8000;
pub const BSS_BASE: u16 = 0x8000;
pub const BSS_END: u16 = 0xF000;
pub const NVRAM_SIZE: usize = 4096;

pub const MMIO = struct {
    pub const PTR_X: u16 = 0xF000; // i16 (0..359 or -1)
    pub const PTR_Y: u16 = 0xF002; // i16 (0..239 or -1)
    pub const PTR_BTN: u16 = 0xF004; // u8: bit0=down, bit1=pressed, bit2=released
    pub const VOLUME: u16 = 0xF008; // u8: 0..100 (hardware rocker controlled)
    pub const VOL_CHANGED: u16 = 0xF009; // u8: 1 when hardware volume changed
    pub const UPTIME_MS: u16 = 0xF00C; // i32
    pub const RNG: u16 = 0xF010; // i32 positive PRNG
    pub const CYCLES: u16 = 0xF014; // i32 instruction count
    pub const FRAME_NUM: u16 = 0xF018; // i32 frame counter
};

pub const Op = enum(u8) {
    nop = 0x00,
    hlt = 0x01,
    yield_frame = 0x02,

    push_i8 = 0x10,
    push_u16 = 0x11,
    push_i32 = 0x12,
    dup = 0x13,
    drop = 0x14,
    swap = 0x15,

    get_local = 0x18,
    set_local = 0x19,

    load8 = 0x20,
    load8s = 0x21,
    load16 = 0x22,
    load32 = 0x23,
    store8 = 0x24,
    store16 = 0x25,
    store32 = 0x26,

    add = 0x30,
    sub = 0x31,
    mul = 0x32,
    div = 0x33,
    mod = 0x34,
    neg = 0x35,

    bit_and = 0x38,
    bit_or = 0x39,
    bit_xor = 0x3A,
    bit_not = 0x3B,
    shl = 0x3C,
    shr = 0x3D,

    cmp_eq = 0x40,
    cmp_ne = 0x41,
    cmp_lt = 0x42,
    cmp_le = 0x43,
    cmp_gt = 0x44,
    cmp_ge = 0x45,
    log_not = 0x46,

    jmp = 0x50,
    jz = 0x51,
    jnz = 0x52,
    call = 0x53,
    ret = 0x54,
    ret_val = 0x55,

    sys = 0x60,
    _,
};

pub const SysTrap = enum(u8) {
    gfx_clear = 0x01,
    gfx_rect = 0x02,
    gfx_dither_rect = 0x03,
    gfx_stroke_rect = 0x04,
    gfx_round_rect = 0x05,
    gfx_circle = 0x06,
    gfx_line = 0x07,
    gfx_text = 0x08,
    gfx_int = 0x09,
    gfx_text_wrapped = 0x0A,
    eink_refresh = 0x0B,
    gfx_pixel = 0x0C,
    gfx_cursor = 0x0D,

    audio_beep = 0x10,
    key_pop = 0x11,

    nvram_read = 0x20,
    nvram_write = 0x21,
    mem_fill = 0x22,
    mem_copy = 0x23,
    _,
};

pub const CallFrame = struct {
    ret_pc: u16 = 0,
    old_fp: usize = 0,
    ret_sp: usize = 0,
};

pub const AudioEvent = struct {
    freq_hz: i32,
    dur_ms: i32,
    waveform: i32,
};

pub const AeriesVm = struct {
    ram: [RAM_SIZE]u8 = @splat(0),
    nvram: [NVRAM_SIZE]u8 = @splat(0),
    rom_image: []const u8 = &.{},

    display: EinkDisplay = .{},

    stack: [1024]i32 = @splat(0),
    sp: usize = 0,
    fp: usize = 0,
    call_stack: [128]CallFrame = @splat(.{}),
    call_sp: usize = 0,
    pc: u16 = 0,

    powered: bool = true,
    halted: bool = false,
    cycles_total: u64 = 0,
    last_frame_cycles: u32 = 0,
    uptime_accum_sec: f64 = 0.0,
    frame_counter: i32 = 0,
    rng_state: u32 = 0xA341316C,

    // Hardware controls & input peripherals
    hw_volume: u8 = 70, // 0..100 in 10% increments
    hw_vol_changed: bool = false,
    ptr_x: i16 = -1,
    ptr_y: i16 = -1,
    ptr_down: bool = false,
    ptr_pressed: bool = false,
    ptr_released: bool = false,

    key_fifo: [32]i32 = @splat(0),
    key_head: usize = 0,
    key_tail: usize = 0,

    last_beep: ?AudioEvent = null,
    beep_count: u32 = 0,

    pub fn loadRomAndBoot(self: *AeriesVm, rom: []const u8) void {
        self.rom_image = rom;
        self.reboot();
    }

    pub fn reboot(self: *AeriesVm) void {
        @memset(&self.ram, 0);
        const copy_len = @min(self.rom_image.len, ROM_MAX_SIZE);
        if (copy_len > 0) {
            @memcpy(self.ram[0..copy_len], self.rom_image[0..copy_len]);
        }
        @memset(&self.stack, 0);
        self.sp = 0;
        self.fp = 0;
        self.call_sp = 0;
        self.pc = 0;
        self.powered = true;
        self.halted = false;
        self.cycles_total = 0;
        self.last_frame_cycles = 0;
        self.uptime_accum_sec = 0.0;
        self.frame_counter = 0;
        self.key_head = 0;
        self.key_tail = 0;
        self.ptr_pressed = false;
        self.ptr_released = false;
        self.hw_vol_changed = false;
        self.display.clear(eink.Col.white);
        self.display.triggerRefresh(true);
        audio.setVolume(@as(f32, @floatFromInt(self.hw_volume)) / 100.0);
    }

    pub fn powerOff(self: *AeriesVm) void {
        if (!self.powered) return;
        self.powered = false;
        self.halted = true;
        self.key_head = 0;
        self.key_tail = 0;
        self.display.renderPoweredOffPlate();
        self.display.triggerRefresh(true);
        audio.beep(330.0, 45, 1);
        audio.beep(220.0, 70, 1);
    }

    pub fn powerOn(self: *AeriesVm) void {
        if (self.powered) return;
        self.reboot();
    }

    pub fn setVolume(self: *AeriesVm, new_vol: u8) void {
        const clamped: u8 = @min(new_vol, 100);
        self.hw_volume = clamped;
        self.hw_vol_changed = true;
        audio.setVolume(@as(f32, @floatFromInt(clamped)) / 100.0);
        if (self.powered and clamped > 0) {
            const pitch: f32 = 420.0 + @as(f32, @floatFromInt(clamped)) * 4.4;
            self.emitBeep(@intFromFloat(pitch), 32, 1);
        }
    }

    pub fn volumeUp(self: *AeriesVm) void {
        self.setVolume(@min(@as(u16, self.hw_volume) + 10, 100));
    }

    pub fn volumeDown(self: *AeriesVm) void {
        self.setVolume(if (self.hw_volume >= 10) self.hw_volume - 10 else 0);
    }

    pub fn setPointer(self: *AeriesVm, x: i16, y: i16, down: bool, pressed: bool, released: bool) void {
        self.ptr_x = x;
        self.ptr_y = y;
        self.ptr_down = down;
        if (pressed) self.ptr_pressed = true;
        if (released) self.ptr_released = true;
    }

    pub fn pushKey(self: *AeriesVm, key_code: u16, unicode: u32) void {
        if (!self.powered) return;
        const next_tail = (self.key_tail + 1) % self.key_fifo.len;
        if (next_tail == self.key_head) return;
        const uni16: u16 = if (unicode <= 0xFFFF) @intCast(unicode) else 0;
        const packed_ev: i32 = (@as(i32, key_code) << 16) | @as(i32, uni16);
        self.key_fifo[self.key_tail] = packed_ev;
        self.key_tail = next_tail;
    }

    fn emitBeep(self: *AeriesVm, freq_hz: i32, dur_ms: i32, waveform: i32) void {
        self.last_beep = .{ .freq_hz = freq_hz, .dur_ms = dur_ms, .waveform = waveform };
        self.beep_count +%= 1;
        if (self.hw_volume > 0 and freq_hz > 20 and dur_ms > 0) {
            audio.beep(@floatFromInt(freq_hz), dur_ms, waveform);
        }
    }

    fn nextRng(self: *AeriesVm) i32 {
        var x = self.rng_state;
        x ^= x << 13;
        x ^= x >> 17;
        x ^= x << 5;
        if (x == 0) x = 0x6D2B79F5;
        self.rng_state = x;
        return @intCast(x & 0x7FFFFFFF);
    }

    inline fn push(self: *AeriesVm, v: i32) void {
        if (self.sp < self.stack.len) {
            self.stack[self.sp] = v;
            self.sp += 1;
        }
    }

    inline fn pop(self: *AeriesVm) i32 {
        if (self.sp == 0) return 0;
        self.sp -= 1;
        return self.stack[self.sp];
    }

    inline fn fetchU8(self: *AeriesVm) u8 {
        const b = self.ram[self.pc];
        self.pc +%= 1;
        return b;
    }

    inline fn fetchU16(self: *AeriesVm) u16 {
        const lo: u16 = self.fetchU8();
        const hi: u16 = self.fetchU8();
        return lo | (hi << 8);
    }

    inline fn fetchI32(self: *AeriesVm) i32 {
        const b0: u32 = self.fetchU8();
        const b1: u32 = self.fetchU8();
        const b2: u32 = self.fetchU8();
        const b3: u32 = self.fetchU8();
        return @bitCast(b0 | (b1 << 8) | (b2 << 16) | (b3 << 24));
    }

    pub fn readU8(self: *AeriesVm, addr: u16) u8 {
        return switch (addr) {
            MMIO.PTR_BTN => (@as(u8, if (self.ptr_down) 1 else 0)) |
                (@as(u8, if (self.ptr_pressed) 2 else 0)) |
                (@as(u8, if (self.ptr_released) 4 else 0)),
            MMIO.VOLUME => self.hw_volume,
            MMIO.VOL_CHANGED => if (self.hw_vol_changed) 1 else 0,
            else => self.ram[addr],
        };
    }

    pub fn readI16(self: *AeriesVm, addr: u16) i16 {
        if (addr == MMIO.PTR_X) return self.ptr_x;
        if (addr == MMIO.PTR_Y) return self.ptr_y;
        const lo: u16 = self.readU8(addr);
        const hi: u16 = self.readU8(addr +% 1);
        return @bitCast(lo | (hi << 8));
    }

    pub fn readI32(self: *AeriesVm, addr: u16) i32 {
        switch (addr) {
            MMIO.UPTIME_MS => return @intFromFloat(@min(self.uptime_accum_sec * 1000.0, 2.0e9)),
            MMIO.RNG => return self.nextRng(),
            MMIO.CYCLES => return @intCast(self.cycles_total & 0x7FFFFFFF),
            MMIO.FRAME_NUM => return self.frame_counter,
            else => {},
        }
        const b0: u32 = self.readU8(addr);
        const b1: u32 = self.readU8(addr +% 1);
        const b2: u32 = self.readU8(addr +% 2);
        const b3: u32 = self.readU8(addr +% 3);
        return @bitCast(b0 | (b1 << 8) | (b2 << 16) | (b3 << 24));
    }

    pub fn writeU8(self: *AeriesVm, addr: u16, val: u8) void {
        if (addr == MMIO.VOL_CHANGED) {
            self.hw_vol_changed = (val != 0);
            return;
        }
        if (addr == MMIO.VOLUME) {
            // Hardware volume is strictly controlled by physical bezel buttons
            return;
        }
        self.ram[addr] = val;
    }

    pub fn writeI16(self: *AeriesVm, addr: u16, val: i16) void {
        const u: u16 = @bitCast(val);
        self.writeU8(addr, @truncate(u));
        self.writeU8(addr +% 1, @truncate(u >> 8));
    }

    pub fn writeI32(self: *AeriesVm, addr: u16, val: i32) void {
        const u: u32 = @bitCast(val);
        self.writeU8(addr, @truncate(u));
        self.writeU8(addr +% 1, @truncate(u >> 8));
        self.writeU8(addr +% 2, @truncate(u >> 16));
        self.writeU8(addr +% 3, @truncate(u >> 24));
    }

    fn ramSliceZ(self: *const AeriesVm, addr_in: i32, max_len_in: i32) []const u8 {
        if (addr_in < 0 or addr_in >= @as(i32, RAM_SIZE) or max_len_in <= 0) return "";
        const start: usize = @intCast(addr_in);
        const cap: usize = @min(@as(usize, @intCast(max_len_in)), RAM_SIZE - start);
        var len: usize = 0;
        while (len < cap and self.ram[start + len] != 0) : (len += 1) {}
        return self.ram[start .. start + len];
    }

    fn execSysTrap(self: *AeriesVm, trap: SysTrap) void {
        switch (trap) {
            .gfx_clear => {
                const col: u8 = @intCast(self.pop() & 0xFF);
                self.display.clear(col);
            },
            .gfx_pixel => {
                const col: u8 = @intCast(self.pop() & 0xFF);
                const y = self.pop();
                const x = self.pop();
                self.display.setPixel(x, y, col);
            },
            .gfx_cursor => {
                const down = (self.pop() != 0);
                const y = self.pop();
                const x = self.pop();
                self.display.drawCursor(x, y, down);
            },
            .gfx_rect => {
                const col: u8 = @intCast(self.pop() & 0xFF);
                const h = self.pop();
                const w = self.pop();
                const y = self.pop();
                const x = self.pop();
                self.display.fillRect(x, y, w, h, col);
            },
            .gfx_dither_rect => {
                const pat: u8 = @intCast(self.pop() & 0xFF);
                const cb: u8 = @intCast(self.pop() & 0xFF);
                const ca: u8 = @intCast(self.pop() & 0xFF);
                const h = self.pop();
                const w = self.pop();
                const y = self.pop();
                const x = self.pop();
                self.display.ditherRect(x, y, w, h, ca, cb, pat);
            },
            .gfx_stroke_rect => {
                const col: u8 = @intCast(self.pop() & 0xFF);
                const h = self.pop();
                const w = self.pop();
                const y = self.pop();
                const x = self.pop();
                self.display.strokeRect(x, y, w, h, col);
            },
            .gfx_round_rect => {
                const bdr: u8 = @intCast(self.pop() & 0xFF);
                const fill: u8 = @intCast(self.pop() & 0xFF);
                const r = self.pop();
                const h = self.pop();
                const w = self.pop();
                const y = self.pop();
                const x = self.pop();
                self.display.roundRect(x, y, w, h, r, fill, bdr);
            },
            .gfx_circle => {
                const bdr: u8 = @intCast(self.pop() & 0xFF);
                const fill: u8 = @intCast(self.pop() & 0xFF);
                const r = self.pop();
                const cy = self.pop();
                const cx = self.pop();
                self.display.circle(cx, cy, r, fill, bdr);
            },
            .gfx_line => {
                const col: u8 = @intCast(self.pop() & 0xFF);
                const y1 = self.pop();
                const x1 = self.pop();
                const y0 = self.pop();
                const x0 = self.pop();
                self.display.line(x0, y0, x1, y1, col);
            },
            .gfx_text => {
                const scale = self.pop();
                const col: u8 = @intCast(self.pop() & 0xFF);
                const max_len = self.pop();
                const addr = self.pop();
                const y = self.pop();
                const x = self.pop();
                self.display.drawText(x, y, self.ramSliceZ(addr, max_len), col, scale);
            },
            .gfx_int => {
                const scale = self.pop();
                const col: u8 = @intCast(self.pop() & 0xFF);
                const val = self.pop();
                const y = self.pop();
                const x = self.pop();
                self.display.drawInt(x, y, val, col, scale);
            },
            .gfx_text_wrapped => {
                const cursor_col: u8 = @intCast(self.pop() & 0xFF);
                const show_cursor = (self.pop() != 0);
                const col: u8 = @intCast(self.pop() & 0xFF);
                const max_len = self.pop();
                const addr = self.pop();
                const line_h = self.pop();
                const max_rows = self.pop();
                const max_cols = self.pop();
                const y = self.pop();
                const x = self.pop();
                self.display.drawTextWrapped(
                    x,
                    y,
                    max_cols,
                    max_rows,
                    line_h,
                    self.ramSliceZ(addr, max_len),
                    col,
                    show_cursor,
                    cursor_col,
                );
            },
            .eink_refresh => {
                const full = (self.pop() != 0);
                self.display.triggerRefresh(full);
            },
            .audio_beep => {
                const wave = self.pop();
                const dur = self.pop();
                const freq = self.pop();
                self.emitBeep(freq, dur, wave);
            },
            .key_pop => {
                if (self.key_head == self.key_tail) {
                    self.push(0);
                } else {
                    const ev = self.key_fifo[self.key_head];
                    self.key_head = (self.key_head + 1) % self.key_fifo.len;
                    self.push(ev);
                }
            },
            .nvram_read => {
                const len_i = self.pop();
                const nv_i = self.pop();
                const dst_i = self.pop();
                if (len_i > 0 and nv_i >= 0 and dst_i >= 0) {
                    const len: usize = @intCast(len_i);
                    const nv: usize = @intCast(nv_i);
                    const dst: usize = @intCast(dst_i);
                    if (nv + len <= NVRAM_SIZE and dst + len <= BSS_END) {
                        @memcpy(self.ram[dst .. dst + len], self.nvram[nv .. nv + len]);
                    }
                }
            },
            .nvram_write => {
                const len_i = self.pop();
                const nv_i = self.pop();
                const src_i = self.pop();
                if (len_i > 0 and nv_i >= 0 and src_i >= 0) {
                    const len: usize = @intCast(len_i);
                    const nv: usize = @intCast(nv_i);
                    const src: usize = @intCast(src_i);
                    if (nv + len <= NVRAM_SIZE and src + len <= RAM_SIZE) {
                        @memcpy(self.nvram[nv .. nv + len], self.ram[src .. src + len]);
                    }
                }
            },
            .mem_fill => {
                const len_i = self.pop();
                const val: u8 = @intCast(self.pop() & 0xFF);
                const dst_i = self.pop();
                if (len_i > 0 and dst_i >= 0) {
                    const len: usize = @intCast(len_i);
                    const dst: usize = @intCast(dst_i);
                    if (dst + len <= BSS_END) {
                        @memset(self.ram[dst .. dst + len], val);
                    }
                }
            },
            .mem_copy => {
                const len_i = self.pop();
                const src_i = self.pop();
                const dst_i = self.pop();
                if (len_i > 0 and src_i >= 0 and dst_i >= 0) {
                    const len: usize = @intCast(len_i);
                    const src: usize = @intCast(src_i);
                    const dst: usize = @intCast(dst_i);
                    if (dst + len <= BSS_END and src + len <= RAM_SIZE) {
                        std.mem.copyForwards(u8, self.ram[dst .. dst + len], self.ram[src .. src + len]);
                    }
                }
            },
            _ => {},
        }
    }

    pub fn runFrame(self: *AeriesVm, dt: f32, max_cycles: u32) void {
        self.display.step(dt);
        if (!self.powered or self.halted) {
            self.ptr_pressed = false;
            self.ptr_released = false;
            self.last_frame_cycles = 0;
            return;
        }

        self.uptime_accum_sec += @as(f64, dt);
        self.frame_counter +%= 1;

        var executed: u32 = 0;
        while (executed < max_cycles and !self.halted) : (executed += 1) {
            const op: Op = @enumFromInt(self.fetchU8());
            switch (op) {
                .nop => {},
                .hlt => {
                    self.halted = true;
                    break;
                },
                .yield_frame => {
                    executed += 1;
                    break;
                },
                .push_i8 => {
                    const v: i8 = @bitCast(self.fetchU8());
                    self.push(v);
                },
                .push_u16 => {
                    self.push(@intCast(self.fetchU16()));
                },
                .push_i32 => {
                    self.push(self.fetchI32());
                },
                .dup => {
                    const v = self.pop();
                    self.push(v);
                    self.push(v);
                },
                .drop => _ = self.pop(),
                .swap => {
                    const b = self.pop();
                    const a = self.pop();
                    self.push(b);
                    self.push(a);
                },
                .get_local => {
                    const slot: usize = self.fetchU8();
                    const idx = self.fp + slot;
                    self.push(if (idx < self.stack.len) self.stack[idx] else 0);
                },
                .set_local => {
                    const slot: usize = self.fetchU8();
                    const v = self.pop();
                    const idx = self.fp + slot;
                    if (idx < self.stack.len) self.stack[idx] = v;
                },
                .load8 => {
                    const addr: u16 = @intCast(self.pop() & 0xFFFF);
                    self.push(self.readU8(addr));
                },
                .load8s => {
                    const addr: u16 = @intCast(self.pop() & 0xFFFF);
                    const s: i8 = @bitCast(self.readU8(addr));
                    self.push(s);
                },
                .load16 => {
                    const addr: u16 = @intCast(self.pop() & 0xFFFF);
                    self.push(self.readI16(addr));
                },
                .load32 => {
                    const addr: u16 = @intCast(self.pop() & 0xFFFF);
                    self.push(self.readI32(addr));
                },
                .store8 => {
                    const v: u8 = @intCast(self.pop() & 0xFF);
                    const addr: u16 = @intCast(self.pop() & 0xFFFF);
                    self.writeU8(addr, v);
                },
                .store16 => {
                    const v: i16 = @truncate(self.pop());
                    const addr: u16 = @intCast(self.pop() & 0xFFFF);
                    self.writeI16(addr, v);
                },
                .store32 => {
                    const v = self.pop();
                    const addr: u16 = @intCast(self.pop() & 0xFFFF);
                    self.writeI32(addr, v);
                },
                .add => {
                    const b = self.pop();
                    const a = self.pop();
                    self.push(a +% b);
                },
                .sub => {
                    const b = self.pop();
                    const a = self.pop();
                    self.push(a -% b);
                },
                .mul => {
                    const b = self.pop();
                    const a = self.pop();
                    self.push(a *% b);
                },
                .div => {
                    const b = self.pop();
                    const a = self.pop();
                    self.push(if (b == 0 or (a == std.math.minInt(i32) and b == -1)) 0 else @divTrunc(a, b));
                },
                .mod => {
                    const b = self.pop();
                    const a = self.pop();
                    self.push(if (b == 0 or (a == std.math.minInt(i32) and b == -1)) 0 else @rem(a, b));
                },
                .neg => self.push(-%self.pop()),
                .bit_and => {
                    const b = self.pop();
                    const a = self.pop();
                    self.push(a & b);
                },
                .bit_or => {
                    const b = self.pop();
                    const a = self.pop();
                    self.push(a | b);
                },
                .bit_xor => {
                    const b = self.pop();
                    const a = self.pop();
                    self.push(a ^ b);
                },
                .bit_not => self.push(~self.pop()),
                .shl => {
                    const b: u5 = @intCast(self.pop() & 31);
                    const a = self.pop();
                    self.push(a << b);
                },
                .shr => {
                    const b: u5 = @intCast(self.pop() & 31);
                    const a: u32 = @bitCast(self.pop());
                    self.push(@bitCast(a >> b));
                },
                .cmp_eq => {
                    const b = self.pop();
                    const a = self.pop();
                    self.push(if (a == b) 1 else 0);
                },
                .cmp_ne => {
                    const b = self.pop();
                    const a = self.pop();
                    self.push(if (a != b) 1 else 0);
                },
                .cmp_lt => {
                    const b = self.pop();
                    const a = self.pop();
                    self.push(if (a < b) 1 else 0);
                },
                .cmp_le => {
                    const b = self.pop();
                    const a = self.pop();
                    self.push(if (a <= b) 1 else 0);
                },
                .cmp_gt => {
                    const b = self.pop();
                    const a = self.pop();
                    self.push(if (a > b) 1 else 0);
                },
                .cmp_ge => {
                    const b = self.pop();
                    const a = self.pop();
                    self.push(if (a >= b) 1 else 0);
                },
                .log_not => self.push(if (self.pop() == 0) 1 else 0),
                .jmp => {
                    self.pc = self.fetchU16();
                },
                .jz => {
                    const tgt = self.fetchU16();
                    if (self.pop() == 0) self.pc = tgt;
                },
                .jnz => {
                    const tgt = self.fetchU16();
                    if (self.pop() != 0) self.pc = tgt;
                },
                .call => {
                    const tgt = self.fetchU16();
                    const n_args: usize = self.fetchU8();
                    const n_locals: usize = @max(@as(usize, self.fetchU8()), n_args);
                    const new_fp = if (self.sp >= n_args) (self.sp - n_args) else 0;
                    var slot = n_args;
                    while (slot < n_locals and new_fp + slot < self.stack.len) : (slot += 1) {
                        self.stack[new_fp + slot] = 0;
                    }
                    if (self.call_sp < self.call_stack.len) {
                        self.call_stack[self.call_sp] = .{
                            .ret_pc = self.pc,
                            .old_fp = self.fp,
                            .ret_sp = new_fp,
                        };
                        self.call_sp += 1;
                    }
                    self.fp = new_fp;
                    self.sp = @min(new_fp + n_locals, self.stack.len);
                    self.pc = tgt;
                },
                .ret => {
                    if (self.call_sp == 0) {
                        self.halted = true;
                        break;
                    }
                    self.call_sp -= 1;
                    const fr = self.call_stack[self.call_sp];
                    self.sp = fr.ret_sp;
                    self.fp = fr.old_fp;
                    self.pc = fr.ret_pc;
                },
                .ret_val => {
                    const rv = self.pop();
                    if (self.call_sp == 0) {
                        self.push(rv);
                        self.halted = true;
                        break;
                    }
                    self.call_sp -= 1;
                    const fr = self.call_stack[self.call_sp];
                    self.sp = fr.ret_sp;
                    self.fp = fr.old_fp;
                    self.pc = fr.ret_pc;
                    self.push(rv);
                },
                .sys => {
                    const trap: SysTrap = @enumFromInt(self.fetchU8());
                    self.execSysTrap(trap);
                },
                _ => {
                    self.halted = true;
                    break;
                },
            }
        }

        self.cycles_total +%= executed;
        self.last_frame_cycles = executed;
        self.ptr_pressed = false;
        self.ptr_released = false;
    }
};

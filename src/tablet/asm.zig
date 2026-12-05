const std = @import("std");
const Allocator = std.mem.Allocator;
const vm_mod = @import("vm.zig");
const Op = vm_mod.Op;
const SysTrap = vm_mod.SysTrap;

pub const CODE_MAX: u16 = 0x6000;
pub const RODATA_BASE: u16 = 0x6000;
pub const RODATA_MAX: u16 = 0x2000;

pub const IfBlock = struct {
    false_patch_pc: u16,
    end_patch_pc: ?u16 = null,
};

pub const WhileBlock = struct {
    top_pc: u16,
    exit_patch_pc: u16 = 0,
};

const FnDef = struct {
    name: []const u8,
    pc: u16,
    n_args: u8,
    n_locals: u8,
};

const CallPatch = struct {
    name: []const u8,
    addr_patch_pc: u16,
    args_patch_pc: u16,
};

/// Structured bytecode assembler that emits an AeriesVM 32 KB ROM image
/// (code at 0x0000..0x5FFF, rodata at 0x6000..0x7FFF) and allocates BSS globals (0x8000..).
pub const Asm = struct {
    gpa: Allocator,
    rom: [vm_mod.ROM_MAX_SIZE]u8 = @splat(0),
    code_len: u16 = 0,
    rodata_len: u16 = 0,
    bss_next: u16 = vm_mod.BSS_BASE,

    fns: std.ArrayList(FnDef) = .empty,
    patches: std.ArrayList(CallPatch) = .empty,

    pub fn init(gpa: Allocator) Asm {
        return .{ .gpa = gpa };
    }

    pub fn deinit(self: *Asm) void {
        self.fns.deinit(self.gpa);
        self.patches.deinit(self.gpa);
    }

    pub fn global(self: *Asm, size: u16) u16 {
        // Align 4-byte+ allocations to 4 bytes for tidy RAM layout
        if (size >= 4 and (self.bss_next & 3) != 0) {
            self.bss_next = (self.bss_next + 3) & ~@as(u16, 3);
        }
        const addr = self.bss_next;
        std.debug.assert(@as(u32, addr) + @as(u32, size) <= vm_mod.BSS_END);
        self.bss_next += size;
        return addr;
    }

    pub fn globalU8(self: *Asm) u16 {
        return self.global(1);
    }

    pub fn globalI32(self: *Asm) u16 {
        return self.global(4);
    }

    pub fn str(self: *Asm, s: []const u8) u16 {
        // Deduplicate identical strings in .rodata
        var scan: u16 = 0;
        while (scan + s.len < self.rodata_len) : (scan += 1) {
            const base = RODATA_BASE + scan;
            if (std.mem.eql(u8, self.rom[base .. base + s.len], s) and self.rom[base + s.len] == 0) {
                if (scan == 0 or self.rom[base - 1] == 0) return base;
            }
        }
        std.debug.assert(@as(u32, self.rodata_len) + s.len + 1 <= RODATA_MAX);
        const addr = RODATA_BASE + self.rodata_len;
        @memcpy(self.rom[addr .. addr + s.len], s);
        self.rom[addr + s.len] = 0;
        self.rodata_len += @intCast(s.len + 1);
        return addr;
    }

    pub fn constBytes(self: *Asm, data: []const u8) u16 {
        std.debug.assert(@as(u32, self.rodata_len) + data.len <= RODATA_MAX);
        const addr = RODATA_BASE + self.rodata_len;
        @memcpy(self.rom[addr .. addr + data.len], data);
        self.rodata_len += @intCast(data.len);
        return addr;
    }

    pub fn emitU8(self: *Asm, b: u8) void {
        std.debug.assert(self.code_len < CODE_MAX);
        self.rom[self.code_len] = b;
        self.code_len += 1;
    }

    pub fn emitOp(self: *Asm, op: Op) void {
        self.emitU8(@intFromEnum(op));
    }

    pub fn emitU16(self: *Asm, v: u16) void {
        self.emitU8(@truncate(v));
        self.emitU8(@truncate(v >> 8));
    }

    pub fn emitI32(self: *Asm, v: i32) void {
        const u: u32 = @bitCast(v);
        self.emitU8(@truncate(u));
        self.emitU8(@truncate(u >> 8));
        self.emitU8(@truncate(u >> 16));
        self.emitU8(@truncate(u >> 24));
    }

    pub fn patchU16(self: *Asm, at_pc: u16, val: u16) void {
        self.rom[at_pc] = @truncate(val);
        self.rom[at_pc + 1] = @truncate(val >> 8);
    }

    pub fn push(self: *Asm, v: i32) void {
        if (v >= -128 and v <= 127) {
            self.emitOp(.push_i8);
            const i8v: i8 = @intCast(v);
            self.emitU8(@bitCast(i8v));
        } else if (v >= 0 and v <= 65535) {
            self.emitOp(.push_u16);
            self.emitU16(@intCast(v));
        } else {
            self.emitOp(.push_i32);
            self.emitI32(v);
        }
    }

    pub fn pushStr(self: *Asm, s: []const u8) void {
        const addr = self.str(s);
        self.push(addr);
    }

    pub fn getLocal(self: *Asm, slot: u8) void {
        self.emitOp(.get_local);
        self.emitU8(slot);
    }

    pub fn setLocal(self: *Asm, slot: u8) void {
        self.emitOp(.set_local);
        self.emitU8(slot);
    }

    pub fn getGlobal8(self: *Asm, addr: u16) void {
        self.push(addr);
        self.emitOp(.load8);
    }

    pub fn setGlobal8(self: *Asm, addr: u16) void {
        // Expects value on top of stack -> swap with addr and store8
        self.push(addr);
        self.emitOp(.swap);
        self.emitOp(.store8);
    }

    pub fn putGlobal8Imm(self: *Asm, addr: u16, val: i32) void {
        self.push(addr);
        self.push(val);
        self.emitOp(.store8);
    }

    pub fn getGlobal32(self: *Asm, addr: u16) void {
        self.push(addr);
        self.emitOp(.load32);
    }

    pub fn setGlobal32(self: *Asm, addr: u16) void {
        self.push(addr);
        self.emitOp(.swap);
        self.emitOp(.store32);
    }

    pub fn putGlobal32Imm(self: *Asm, addr: u16, val: i32) void {
        self.push(addr);
        self.push(val);
        self.emitOp(.store32);
    }

    pub fn getMmio16(self: *Asm, addr: u16) void {
        self.push(addr);
        self.emitOp(.load16);
    }

    // Arithmetic & comparisons
    pub fn add(self: *Asm) void { self.emitOp(.add); }
    pub fn sub(self: *Asm) void { self.emitOp(.sub); }
    pub fn mul(self: *Asm) void { self.emitOp(.mul); }
    pub fn div(self: *Asm) void { self.emitOp(.div); }
    pub fn mod(self: *Asm) void { self.emitOp(.mod); }
    pub fn neg(self: *Asm) void { self.emitOp(.neg); }
    pub fn bitAnd(self: *Asm) void { self.emitOp(.bit_and); }
    pub fn bitOr(self: *Asm) void { self.emitOp(.bit_or); }
    pub fn bitXor(self: *Asm) void { self.emitOp(.bit_xor); }
    pub fn shl(self: *Asm) void { self.emitOp(.shl); }
    pub fn shr(self: *Asm) void { self.emitOp(.shr); }
    pub fn eq(self: *Asm) void { self.emitOp(.cmp_eq); }
    pub fn ne(self: *Asm) void { self.emitOp(.cmp_ne); }
    pub fn lt(self: *Asm) void { self.emitOp(.cmp_lt); }
    pub fn le(self: *Asm) void { self.emitOp(.cmp_le); }
    pub fn gt(self: *Asm) void { self.emitOp(.cmp_gt); }
    pub fn ge(self: *Asm) void { self.emitOp(.cmp_ge); }
    pub fn logNot(self: *Asm) void { self.emitOp(.log_not); }
    pub fn dup(self: *Asm) void { self.emitOp(.dup); }
    pub fn drop(self: *Asm) void { self.emitOp(.drop); }
    pub fn swap(self: *Asm) void { self.emitOp(.swap); }
    pub fn yieldFrame(self: *Asm) void { self.emitOp(.yield_frame); }
    pub fn ret(self: *Asm) void { self.emitOp(.ret); }
    pub fn retVal(self: *Asm) void { self.emitOp(.ret_val); }

    pub fn sys(self: *Asm, trap: SysTrap) void {
        self.emitOp(.sys);
        self.emitU8(@intFromEnum(trap));
    }

    // Structured control flow
    pub fn beginIf(self: *Asm) IfBlock {
        self.emitOp(.jz);
        const patch = self.code_len;
        self.emitU16(0);
        return .{ .false_patch_pc = patch };
    }

    pub fn beginElse(self: *Asm, blk: *IfBlock) void {
        self.emitOp(.jmp);
        const end_patch = self.code_len;
        self.emitU16(0);
        self.patchU16(blk.false_patch_pc, self.code_len);
        blk.end_patch_pc = end_patch;
    }

    pub fn endIf(self: *Asm, blk: IfBlock) void {
        if (blk.end_patch_pc) |ep| {
            self.patchU16(ep, self.code_len);
        } else {
            self.patchU16(blk.false_patch_pc, self.code_len);
        }
    }

    pub fn beginWhile(self: *Asm) WhileBlock {
        return .{ .top_pc = self.code_len };
    }

    pub fn condWhile(self: *Asm, w: *WhileBlock) void {
        self.emitOp(.jz);
        w.exit_patch_pc = self.code_len;
        self.emitU16(0);
    }

    pub fn endWhile(self: *Asm, w: WhileBlock) void {
        self.emitOp(.jmp);
        self.emitU16(w.top_pc);
        self.patchU16(w.exit_patch_pc, self.code_len);
    }

    pub fn defFn(self: *Asm, name: []const u8, n_args: u8, n_locals: u8) !void {
        try self.fns.append(self.gpa, .{
            .name = name,
            .pc = self.code_len,
            .n_args = n_args,
            .n_locals = n_locals,
        });
    }

    pub fn call(self: *Asm, name: []const u8) !void {
        self.emitOp(.call);
        const addr_p = self.code_len;
        self.emitU16(0);
        const args_p = self.code_len;
        self.emitU8(0);
        self.emitU8(0);
        try self.patches.append(self.gpa, .{
            .name = name,
            .addr_patch_pc = addr_p,
            .args_patch_pc = args_p,
        });
    }

    pub fn linkAndAllocRom(self: *Asm) ![]u8 {
        for (self.patches.items) |p| {
            var found: ?FnDef = null;
            for (self.fns.items) |f| {
                if (std.mem.eql(u8, f.name, p.name)) {
                    found = f;
                    break;
                }
            }
            const f = found orelse return error.UnresolvedVmSymbol;
            self.patchU16(p.addr_patch_pc, f.pc);
            self.rom[p.args_patch_pc] = f.n_args;
            self.rom[p.args_patch_pc + 1] = f.n_locals;
        }
        const total_len: usize = if (self.rodata_len > 0)
            (@as(usize, RODATA_BASE) + @as(usize, self.rodata_len))
        else
            @as(usize, self.code_len);
        return try self.gpa.dupe(u8, self.rom[0..total_len]);
    }
};

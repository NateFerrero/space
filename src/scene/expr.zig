const std = @import("std");
const math = std.math;
const Allocator = std.mem.Allocator;
const m = @import("../math.zig");

pub const ExprType = enum {
    scalar,
    vec3,
};

pub const BinOp = enum {
    add,
    sub,
    mul,
    div,
    pow,
};

pub const FuncKind = enum {
    sin,
    cos,
    tan,
    asin,
    acos,
    atan,
    atan2,
    abs,
    sign,
    floor,
    ceil,
    fract,
    sqrt,
    exp,
    log,
    min,
    max,
    pow,
    mod,
    step,
    clamp,
    mix,
    smoothstep,
    length,
    normalize,
    dot,
    vec3,
    hash,
    noise,
};

pub const NodeIndex = u32;

pub const Node = union(enum) {
    number: f32,
    ident: []const u8,
    neg: NodeIndex,
    binary: struct {
        op: BinOp,
        lhs: NodeIndex,
        rhs: NodeIndex,
    },
    vec3_lit: [3]NodeIndex,
    swizzle: struct {
        target: NodeIndex,
        comp: u8,
    },
    call: struct {
        func: FuncKind,
        args: [3]NodeIndex,
        arg_count: u8,
    },
};

pub const Expr = struct {
    source: []const u8,
    nodes: []const Node,
    types: []const ExprType,
    root: NodeIndex,
    result_type: ExprType,
    uses_t: bool,

    pub const VarEntry = struct {
        name: []const u8,
        val: f32,
    };

    pub fn evalScalar(self: *const Expr, t: f32, vars: []const VarEntry) f32 {
        return self.evalNode(self.root, t, vars).x;
    }

    pub fn evalVec3(self: *const Expr, t: f32, vars: []const VarEntry) m.Vec3 {
        const v = self.evalNode(self.root, t, vars);
        if (self.result_type == .scalar) return m.Vec3.init(v.x, v.x, v.x);
        return v;
    }

    fn evalNode(self: *const Expr, idx: NodeIndex, t: f32, vars: []const VarEntry) m.Vec3 {
        const ty = self.types[idx];
        return switch (self.nodes[idx]) {
            .number => |v| m.Vec3.init(v, v, v),
            .ident => |nm| blk: {
                if (std.mem.eql(u8, nm, "t")) break :blk m.Vec3.init(t, t, t);
                if (std.mem.eql(u8, nm, "pi")) break :blk m.Vec3.init(math.pi, math.pi, math.pi);
                if (std.mem.eql(u8, nm, "tau")) break :blk m.Vec3.init(math.tau, math.tau, math.tau);
                for (vars) |ve| {
                    if (std.mem.eql(u8, ve.name, nm)) break :blk m.Vec3.init(ve.val, ve.val, ve.val);
                }
                break :blk m.Vec3.zero;
            },
            .neg => |op| self.evalNode(op, t, vars).neg(),
            .binary => |b| blk: {
                const lv = self.evalNode(b.lhs, t, vars);
                const rv = self.evalNode(b.rhs, t, vars);
                break :blk switch (b.op) {
                    .add => lv.add(rv),
                    .sub => lv.sub(rv),
                    .mul => lv.mul(rv),
                    .div => m.Vec3.init(
                        if (@abs(rv.x) > 1e-6) lv.x / rv.x else 0,
                        if (@abs(rv.y) > 1e-6) lv.y / rv.y else 0,
                        if (@abs(rv.z) > 1e-6) lv.z / rv.z else 0,
                    ),
                    .pow => m.Vec3.init(
                        math.pow(f32, @max(lv.x, 0), rv.x),
                        math.pow(f32, @max(lv.y, 0), rv.y),
                        math.pow(f32, @max(lv.z, 0), rv.z),
                    ),
                };
            },
            .vec3_lit => |comps| m.Vec3.init(
                self.evalNode(comps[0], t, vars).x,
                self.evalNode(comps[1], t, vars).x,
                self.evalNode(comps[2], t, vars).x,
            ),
            .swizzle => |sw| blk: {
                const tv = self.evalNode(sw.target, t, vars);
                const c = switch (sw.comp) {
                    0 => tv.x,
                    1 => tv.y,
                    else => tv.z,
                };
                break :blk m.Vec3.init(c, c, c);
            },
            .call => |c| blk: {
                const a0 = if (c.arg_count >= 1) self.evalNode(c.args[0], t, vars) else m.Vec3.zero;
                const a1 = if (c.arg_count >= 2) self.evalNode(c.args[1], t, vars) else m.Vec3.zero;
                const a2 = if (c.arg_count >= 3) self.evalNode(c.args[2], t, vars) else m.Vec3.zero;
                break :blk switch (c.func) {
                    .sin => mapV(a0, struct { fn f(x: f32) f32 { return @sin(x); } }.f),
                    .cos => mapV(a0, struct { fn f(x: f32) f32 { return @cos(x); } }.f),
                    .tan => mapV(a0, struct { fn f(x: f32) f32 { return @tan(x); } }.f),
                    .asin => mapV(a0, struct { fn f(x: f32) f32 { return math.asin(m.clamp(x, -1, 1)); } }.f),
                    .acos => mapV(a0, struct { fn f(x: f32) f32 { return math.acos(m.clamp(x, -1, 1)); } }.f),
                    .atan => mapV(a0, struct { fn f(x: f32) f32 { return math.atan(x); } }.f),
                    .atan2 => m.Vec3.init(math.atan2(a0.x, a1.x), math.atan2(a0.y, a1.y), math.atan2(a0.z, a1.z)),
                    .abs => m.Vec3.init(@abs(a0.x), @abs(a0.y), @abs(a0.z)),
                    .sign => mapV(a0, struct { fn f(x: f32) f32 { return if (x > 0) 1 else if (x < 0) -1 else 0; } }.f),
                    .floor => m.Vec3.init(@floor(a0.x), @floor(a0.y), @floor(a0.z)),
                    .ceil => m.Vec3.init(@ceil(a0.x), @ceil(a0.y), @ceil(a0.z)),
                    .fract => m.Vec3.init(a0.x - @floor(a0.x), a0.y - @floor(a0.y), a0.z - @floor(a0.z)),
                    .sqrt => m.Vec3.init(@sqrt(@max(a0.x, 0)), @sqrt(@max(a0.y, 0)), @sqrt(@max(a0.z, 0))),
                    .exp => m.Vec3.init(@exp(a0.x), @exp(a0.y), @exp(a0.z)),
                    .log => m.Vec3.init(@log(@max(a0.x, 1e-6)), @log(@max(a0.y, 1e-6)), @log(@max(a0.z, 1e-6))),
                    .min => m.Vec3.init(@min(a0.x, a1.x), @min(a0.y, a1.y), @min(a0.z, a1.z)),
                    .max => m.Vec3.init(@max(a0.x, a1.x), @max(a0.y, a1.y), @max(a0.z, a1.z)),
                    .pow => m.Vec3.init(math.pow(f32, @max(a0.x, 0), a1.x), math.pow(f32, @max(a0.y, 0), a1.y), math.pow(f32, @max(a0.z, 0), a1.z)),
                    .mod => m.Vec3.init(
                        if (@abs(a1.x) > 1e-6) @mod(a0.x, a1.x) else 0,
                        if (@abs(a1.y) > 1e-6) @mod(a0.y, a1.y) else 0,
                        if (@abs(a1.z) > 1e-6) @mod(a0.z, a1.z) else 0,
                    ),
                    .step => m.Vec3.init(if (a1.x < a0.x) 0 else 1, if (a1.y < a0.y) 0 else 1, if (a1.z < a0.z) 0 else 1),
                    .clamp => m.Vec3.init(m.clamp(a0.x, a1.x, a2.x), m.clamp(a0.y, a1.y, a2.y), m.clamp(a0.z, a1.z, a2.z)),
                    .mix => m.Vec3.init(m.lerp(a0.x, a1.x, a2.x), m.lerp(a0.y, a1.y, a2.y), m.lerp(a0.z, a1.z, a2.z)),
                    .smoothstep => m.Vec3.init(m.smoothstep(a0.x, a1.x, a2.x), m.smoothstep(a0.y, a1.y, a2.y), m.smoothstep(a0.z, a1.z, a2.z)),
                    .length => blk2: {
                        const l = if (self.types[c.args[0]] == .vec3) a0.len() else @abs(a0.x);
                        break :blk2 m.Vec3.init(l, l, l);
                    },
                    .normalize => a0.normalize(),
                    .dot => blk2: {
                        const d = a0.dot(a1);
                        break :blk2 m.Vec3.init(d, d, d);
                    },
                    .vec3 => if (c.arg_count == 1) m.Vec3.init(a0.x, a0.x, a0.x) else m.Vec3.init(a0.x, a1.x, a2.x),
                    .hash => blk2: {
                        const h = fract1(@sin(a0.x * 127.1 + a0.y * 311.7) * 43758.5453);
                        break :blk2 m.Vec3.init(h, h, h);
                    },
                    .noise => blk2: {
                        const i = @floor(a0.x);
                        const f = a0.x - i;
                        const u = f * f * (3.0 - 2.0 * f);
                        const n = m.lerp(fract1(@sin(i * 127.1) * 43758.5453), fract1(@sin((i + 1.0) * 127.1) * 43758.5453), u);
                        _ = ty;
                        break :blk2 m.Vec3.init(n, n, n);
                    },
                };
            },
        };
    }
};

fn fract1(x: f32) f32 {
    return x - @floor(x);
}

fn mapV(v: m.Vec3, comptime f: fn (f32) f32) m.Vec3 {
    return m.Vec3.init(f(v.x), f(v.y), f(v.z));
}

pub const ParseError = error{
    UnexpectedToken,
    UnexpectedEof,
    InvalidNumber,
    UnknownFunction,
    WrongArgCount,
    TypeMismatch,
    InvalidSwizzle,
    OutOfMemory,
};

const TokenKind = enum {
    eof,
    number,
    ident,
    plus,
    minus,
    star,
    slash,
    caret,
    lparen,
    rparen,
    lbracket,
    rbracket,
    comma,
    dot,
};

const Token = struct {
    kind: TokenKind,
    text: []const u8,
    pos: usize,
};

const Lexer = struct {
    src: []const u8,
    pos: usize = 0,

    fn next(self: *Lexer) Token {
        while (self.pos < self.src.len) {
            const c = self.src[self.pos];
            if (c == ' ' or c == '\t' or c == '\n' or c == '\r') {
                self.pos += 1;
            } else break;
        }
        if (self.pos >= self.src.len) {
            return .{ .kind = .eof, .text = "", .pos = self.pos };
        }
        const start = self.pos;
        const c = self.src[self.pos];
        switch (c) {
            '+' => { self.pos += 1; return .{ .kind = .plus, .text = self.src[start..self.pos], .pos = start }; },
            '-' => { self.pos += 1; return .{ .kind = .minus, .text = self.src[start..self.pos], .pos = start }; },
            '*' => { self.pos += 1; return .{ .kind = .star, .text = self.src[start..self.pos], .pos = start }; },
            '/' => { self.pos += 1; return .{ .kind = .slash, .text = self.src[start..self.pos], .pos = start }; },
            '^' => { self.pos += 1; return .{ .kind = .caret, .text = self.src[start..self.pos], .pos = start }; },
            '(' => { self.pos += 1; return .{ .kind = .lparen, .text = self.src[start..self.pos], .pos = start }; },
            ')' => { self.pos += 1; return .{ .kind = .rparen, .text = self.src[start..self.pos], .pos = start }; },
            '[' => { self.pos += 1; return .{ .kind = .lbracket, .text = self.src[start..self.pos], .pos = start }; },
            ']' => { self.pos += 1; return .{ .kind = .rbracket, .text = self.src[start..self.pos], .pos = start }; },
            ',' => { self.pos += 1; return .{ .kind = .comma, .text = self.src[start..self.pos], .pos = start }; },
            '.' => {
                if (self.pos + 1 < self.src.len and std.ascii.isDigit(self.src[self.pos + 1])) {
                    return self.lexNumber(start);
                }
                self.pos += 1;
                return .{ .kind = .dot, .text = self.src[start..self.pos], .pos = start };
            },
            else => {},
        }
        if (std.ascii.isDigit(c)) return self.lexNumber(start);
        if (std.ascii.isAlphabetic(c) or c == '_') {
            self.pos += 1;
            while (self.pos < self.src.len) {
                const ch = self.src[self.pos];
                if (std.ascii.isAlphanumeric(ch) or ch == '_') {
                    self.pos += 1;
                } else break;
            }
            return .{ .kind = .ident, .text = self.src[start..self.pos], .pos = start };
        }
        self.pos += 1;
        return .{ .kind = .eof, .text = self.src[start..self.pos], .pos = start };
    }

    fn lexNumber(self: *Lexer, start: usize) Token {
        var saw_dot = false;
        while (self.pos < self.src.len) {
            const ch = self.src[self.pos];
            if (std.ascii.isDigit(ch)) {
                self.pos += 1;
            } else if (ch == '.' and !saw_dot) {
                saw_dot = true;
                self.pos += 1;
            } else if (ch == 'e' or ch == 'E') {
                self.pos += 1;
                if (self.pos < self.src.len and (self.src[self.pos] == '+' or self.src[self.pos] == '-')) {
                    self.pos += 1;
                }
            } else break;
        }
        return .{ .kind = .number, .text = self.src[start..self.pos], .pos = start };
    }
};

fn lookupFunc(name: []const u8) ?FuncKind {
    const map = std.StaticStringMap(FuncKind).initComptime(.{
        .{ "sin", .sin },
        .{ "cos", .cos },
        .{ "tan", .tan },
        .{ "asin", .asin },
        .{ "acos", .acos },
        .{ "atan", .atan },
        .{ "atan2", .atan2 },
        .{ "abs", .abs },
        .{ "sign", .sign },
        .{ "floor", .floor },
        .{ "ceil", .ceil },
        .{ "fract", .fract },
        .{ "sqrt", .sqrt },
        .{ "exp", .exp },
        .{ "log", .log },
        .{ "min", .min },
        .{ "max", .max },
        .{ "pow", .pow },
        .{ "mod", .mod },
        .{ "step", .step },
        .{ "clamp", .clamp },
        .{ "mix", .mix },
        .{ "smoothstep", .smoothstep },
        .{ "length", .length },
        .{ "normalize", .normalize },
        .{ "dot", .dot },
        .{ "vec3", .vec3 },
        .{ "hash", .hash },
        .{ "noise", .noise },
    });
    return map.get(name);
}

const Parser = struct {
    gpa: Allocator,
    lexer: Lexer,
    cur: Token,
    nodes: std.ArrayList(Node) = .empty,
    types: std.ArrayList(ExprType) = .empty,
    uses_t: bool = false,

    fn advance(self: *Parser) Token {
        const prev = self.cur;
        self.cur = self.lexer.next();
        return prev;
    }

    fn pushNode(self: *Parser, node: Node, ty: ExprType) !NodeIndex {
        const idx: NodeIndex = @intCast(self.nodes.items.len);
        try self.nodes.append(self.gpa, node);
        try self.types.append(self.gpa, ty);
        return idx;
    }

    fn parseExpr(self: *Parser, min_prec: u8) ParseError!NodeIndex {
        var lhs = try self.parseUnary();
        while (true) {
            const op_info: ?struct { op: BinOp, prec: u8, right_assoc: bool } = switch (self.cur.kind) {
                .plus => .{ .op = .add, .prec = 10, .right_assoc = false },
                .minus => .{ .op = .sub, .prec = 10, .right_assoc = false },
                .star => .{ .op = .mul, .prec = 20, .right_assoc = false },
                .slash => .{ .op = .div, .prec = 20, .right_assoc = false },
                .caret => .{ .op = .pow, .prec = 30, .right_assoc = true },
                else => null,
            };
            const info = op_info orelse break;
            if (info.prec < min_prec) break;
            _ = self.advance();
            const next_min = if (info.right_assoc) info.prec else info.prec + 1;
            const rhs = try self.parseExpr(next_min);
            const lt = self.types.items[lhs];
            const rt = self.types.items[rhs];
            const res_ty: ExprType = if (lt == .vec3 or rt == .vec3) .vec3 else .scalar;
            lhs = try self.pushNode(.{ .binary = .{ .op = info.op, .lhs = lhs, .rhs = rhs } }, res_ty);
        }
        return lhs;
    }

    fn parseUnary(self: *Parser) ParseError!NodeIndex {
        if (self.cur.kind == .minus) {
            _ = self.advance();
            const operand = try self.parseUnary();
            const ty = self.types.items[operand];
            return self.pushNode(.{ .neg = operand }, ty);
        }
        if (self.cur.kind == .plus) {
            _ = self.advance();
            return self.parseUnary();
        }
        return self.parsePostfix();
    }

    fn parsePostfix(self: *Parser) ParseError!NodeIndex {
        var e = try self.parsePrimary();
        while (self.cur.kind == .dot) {
            _ = self.advance();
            if (self.cur.kind != .ident or self.cur.text.len != 1) return error.InvalidSwizzle;
            const ch = self.cur.text[0];
            _ = self.advance();
            const comp: u8 = switch (ch) {
                'x', 'r' => 0,
                'y', 'g' => 1,
                'z', 'b' => 2,
                else => return error.InvalidSwizzle,
            };
            if (self.types.items[e] != .vec3) return error.TypeMismatch;
            e = try self.pushNode(.{ .swizzle = .{ .target = e, .comp = comp } }, .scalar);
        }
        return e;
    }

    fn parsePrimary(self: *Parser) ParseError!NodeIndex {
        switch (self.cur.kind) {
            .number => {
                const tok = self.advance();
                const v = std.fmt.parseFloat(f32, tok.text) catch return error.InvalidNumber;
                return self.pushNode(.{ .number = v }, .scalar);
            },
            .ident => {
                const tok = self.advance();
                if (self.cur.kind == .lparen) return self.parseCall(tok.text);
                if (std.mem.eql(u8, tok.text, "t")) self.uses_t = true;
                return self.pushNode(.{ .ident = tok.text }, .scalar);
            },
            .lparen => {
                _ = self.advance();
                const inner = try self.parseExpr(0);
                if (self.cur.kind != .rparen) return error.UnexpectedToken;
                _ = self.advance();
                return inner;
            },
            .lbracket => {
                _ = self.advance();
                var comps: [3]NodeIndex = undefined;
                for (0..3) |i| {
                    comps[i] = try self.parseExpr(0);
                    if (self.types.items[comps[i]] != .scalar) return error.TypeMismatch;
                    if (i < 2) {
                        if (self.cur.kind != .comma) return error.UnexpectedToken;
                        _ = self.advance();
                    }
                }
                if (self.cur.kind != .rbracket) return error.UnexpectedToken;
                _ = self.advance();
                return self.pushNode(.{ .vec3_lit = comps }, .vec3);
            },
            .eof => return error.UnexpectedEof,
            else => return error.UnexpectedToken,
        }
    }

    fn parseCall(self: *Parser, name: []const u8) ParseError!NodeIndex {
        const func = lookupFunc(name) orelse return error.UnknownFunction;
        _ = self.advance();
        var args: [3]NodeIndex = .{ 0, 0, 0 };
        var count: u8 = 0;
        if (self.cur.kind != .rparen) {
            while (true) {
                if (count >= 3) return error.WrongArgCount;
                args[count] = try self.parseExpr(0);
                count += 1;
                if (self.cur.kind == .comma) {
                    _ = self.advance();
                } else break;
            }
        }
        if (self.cur.kind != .rparen) return error.UnexpectedToken;
        _ = self.advance();

        const res_ty: ExprType = switch (func) {
            .sin, .cos, .tan, .asin, .acos, .atan, .abs, .sign, .floor, .ceil, .fract, .sqrt, .exp, .log => blk: {
                if (count != 1) return error.WrongArgCount;
                break :blk self.types.items[args[0]];
            },
            .atan2, .min, .max, .pow, .mod, .step => blk: {
                if (count != 2) return error.WrongArgCount;
                const t0 = self.types.items[args[0]];
                const t1 = self.types.items[args[1]];
                break :blk if (t0 == .vec3 or t1 == .vec3) .vec3 else .scalar;
            },
            .clamp, .mix, .smoothstep => blk: {
                if (count != 3) return error.WrongArgCount;
                const t0 = self.types.items[args[0]];
                const t1 = self.types.items[args[1]];
                const t2 = self.types.items[args[2]];
                break :blk if (t0 == .vec3 or t1 == .vec3 or t2 == .vec3) .vec3 else .scalar;
            },
            .length => blk: {
                if (count != 1) return error.WrongArgCount;
                break :blk .scalar;
            },
            .normalize => blk: {
                if (count != 1 or self.types.items[args[0]] != .vec3) return error.TypeMismatch;
                break :blk .vec3;
            },
            .dot => blk: {
                if (count != 2 or self.types.items[args[0]] != .vec3 or self.types.items[args[1]] != .vec3) return error.TypeMismatch;
                break :blk .scalar;
            },
            .vec3 => blk: {
                if (count != 1 and count != 3) return error.WrongArgCount;
                break :blk .vec3;
            },
            .hash, .noise => blk: {
                if (count != 1) return error.WrongArgCount;
                break :blk .scalar;
            },
        };

        return self.pushNode(.{ .call = .{
            .func = func,
            .args = args,
            .arg_count = count,
        } }, res_ty);
    }
};

pub fn parse(arena: Allocator, source: []const u8) ParseError!Expr {
    const src_copy = try arena.dupe(u8, source);
    var lexer = Lexer{ .src = src_copy };
    const first = lexer.next();
    var p = Parser{
        .gpa = arena,
        .lexer = lexer,
        .cur = first,
    };
    const root = try p.parseExpr(0);
    if (p.cur.kind != .eof) return error.UnexpectedToken;
    return .{
        .source = src_copy,
        .nodes = p.nodes.items,
        .types = p.types.items,
        .root = root,
        .result_type = p.types.items[root],
        .uses_t = p.uses_t,
    };
}

test "parse and evaluate expressions" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const e1 = try parse(alloc, "0.5 + 0.5 * cos(0.0)");
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), e1.evalScalar(0.0, &.{}), 1e-5);

    const e2 = try parse(alloc, "[1.0, 2.0 + t, 3.0 * pulse]");
    const v = e2.evalVec3(4.0, &.{.{ .name = "pulse", .val = 2.0 }});
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), v.x, 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 6.0), v.y, 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 6.0), v.z, 1e-5);
}

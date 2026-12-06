const std = @import("std");
const Allocator = std.mem.Allocator;
const Ast = std.zig.Ast;
const Zoir = std.zig.Zoir;
const ZonGen = std.zig.ZonGen;

const m = @import("../math.zig");
const cam_mod = @import("../camera.zig");
const expr = @import("expr.zig");
const kf = @import("keyframes.zig");
const model = @import("model.zig");

pub const Diagnostic = struct {
    line: usize = 1,
    col: usize = 1,
    message: []const u8 = "",
};

pub const ParseResult = union(enum) {
    ok: model.Scene,
    err: struct {
        diag: Diagnostic,
        owned_msg: []u8,
        gpa: Allocator,

        pub fn deinit(self: *@This()) void {
            self.gpa.free(self.owned_msg);
        }
    },
};

const Walker = struct {
    gpa: Allocator,
    arena: Allocator,
    ast: *const Ast,
    zoir: *const Zoir,
    file_label: []const u8,
    materials: std.ArrayList(model.Material) = .empty,
    diag_line: usize = 1,
    diag_col: usize = 1,
    diag_msg: []u8 = &.{},

    const WalkError = error{ SemanticError, OutOfMemory };

    fn failAt(self: *Walker, idx: Zoir.Node.Index, comptime fmt: []const u8, args: anytype) WalkError {
        const ast_node = idx.getAstNode(self.zoir);
        const tok = self.ast.nodeMainToken(ast_node);
        const loc = self.ast.tokenLocation(0, tok);
        self.diag_line = loc.line + 1;
        self.diag_col = loc.column + 1;
        if (self.diag_msg.len > 0) self.gpa.free(self.diag_msg);
        self.diag_msg = std.fmt.allocPrint(self.gpa, "{s}:{d}:{d}: " ++ fmt, .{ self.file_label, self.diag_line, self.diag_col } ++ args) catch return error.OutOfMemory;
        return error.SemanticError;
    }

    fn asFloat(self: *Walker, idx: Zoir.Node.Index) WalkError!f32 {
        return switch (idx.get(self.zoir)) {
            .int_literal => |il| switch (il) {
                .small => |v| @floatFromInt(v),
                .big => |b| blk: {
                    const f = b.toFloat(f64, .nearest_even);
                    break :blk @floatCast(f[0]);
                },
            },
            .float_literal => |f| @floatCast(f),
            else => self.failAt(idx, "expected number", .{}),
        };
    }

    fn asBool(self: *Walker, idx: Zoir.Node.Index) WalkError!bool {
        return switch (idx.get(self.zoir)) {
            .true => true,
            .false => false,
            else => self.failAt(idx, "expected boolean", .{}),
        };
    }

    fn asString(self: *Walker, idx: Zoir.Node.Index) WalkError![]const u8 {
        return switch (idx.get(self.zoir)) {
            .string_literal => |s| try self.arena.dupe(u8, s),
            else => self.failAt(idx, "expected string literal", .{}),
        };
    }

    fn asEnumName(self: *Walker, idx: Zoir.Node.Index) WalkError![]const u8 {
        return switch (idx.get(self.zoir)) {
            .enum_literal => |nts| nts.get(self.zoir),
            .string_literal => |s| s,
            else => self.failAt(idx, "expected enum literal (e.g. .name)", .{}),
        };
    }

    fn asVec2Const(self: *Walker, idx: Zoir.Node.Index) WalkError!m.Vec2 {
        switch (idx.get(self.zoir)) {
            .array_literal => |range| {
                if (range.len != 2) return self.failAt(idx, "expected 2-element tuple .{{ x, y }}, got {d}", .{range.len});
                return m.Vec2.init(try self.asFloat(range.at(0)), try self.asFloat(range.at(1)));
            },
            .int_literal, .float_literal => {
                const v = try self.asFloat(idx);
                return m.Vec2.init(v, v);
            },
            else => return self.failAt(idx, "expected vec2 .{{ x, y }}", .{}),
        }
    }

    fn asVec3Const(self: *Walker, idx: Zoir.Node.Index) WalkError!m.Vec3 {
        switch (idx.get(self.zoir)) {
            .array_literal => |range| {
                if (range.len != 3) return self.failAt(idx, "expected 3-element tuple .{{ x, y, z }}, got {d}", .{range.len});
                const x = try self.asFloat(range.at(0));
                const y = try self.asFloat(range.at(1));
                const z = try self.asFloat(range.at(2));
                return m.Vec3.init(x, y, z);
            },
            .int_literal, .float_literal => {
                const v = try self.asFloat(idx);
                return m.Vec3.init(v, v, v);
            },
            else => return self.failAt(idx, "expected vec3 .{{ x, y, z }}", .{}),
        }
    }

    fn parseEase(self: *Walker, idx: Zoir.Node.Index) WalkError!kf.Ease {
        const name = try self.asEnumName(idx);
        const map = std.StaticStringMap(kf.Ease).initComptime(.{
            .{ "linear", .linear },
            .{ "in_quad", .in_quad },
            .{ "out_quad", .out_quad },
            .{ "in_out_quad", .in_out_quad },
            .{ "in_cubic", .in_cubic },
            .{ "out_cubic", .out_cubic },
            .{ "in_out_cubic", .in_out_cubic },
            .{ "in_out_expo", .in_out_expo },
            .{ "smoothstep", .smoothstep },
        });
        return map.get(name) orelse self.failAt(idx, "unknown ease '{s}'", .{name});
    }

    fn parseLoopMode(self: *Walker, idx: Zoir.Node.Index) WalkError!kf.LoopMode {
        const name = try self.asEnumName(idx);
        if (std.mem.eql(u8, name, "clamp")) return .clamp;
        if (std.mem.eql(u8, name, "loop")) return .loop;
        if (std.mem.eql(u8, name, "ping_pong")) return .ping_pong;
        return self.failAt(idx, "unknown loop mode '{s}'", .{name});
    }

    fn parseScalarVal(self: *Walker, idx: Zoir.Node.Index) WalkError!model.ScalarVal {
        switch (idx.get(self.zoir)) {
            .int_literal, .float_literal => return .{ .constant = try self.asFloat(idx) },
            .string_literal => |src| {
                const e = expr.parse(self.arena, src) catch |err| {
                    return self.failAt(idx, "expression error ({s}) in \"{s}\"", .{ @errorName(err), src });
                };
                if (e.result_type != .scalar) return self.failAt(idx, "expression must evaluate to scalar: \"{s}\"", .{src});
                return .{ .expr = e };
            },
            .struct_literal => |st| {
                var keys_node: ?Zoir.Node.Index = null;
                var loop_mode: kf.LoopMode = .loop;
                for (st.names, 0..) |nm, i| {
                    const field_name = nm.get(self.zoir);
                    const val_idx = st.vals.at(@intCast(i));
                    if (std.mem.eql(u8, field_name, "keys")) {
                        keys_node = val_idx;
                    } else if (std.mem.eql(u8, field_name, "loop")) {
                        loop_mode = try self.parseLoopMode(val_idx);
                    } else {
                        return self.failAt(val_idx, "unknown scalar track field '.{s}'", .{field_name});
                    }
                }
                const kn = keys_node orelse return self.failAt(idx, "keyframe track missing '.keys'", .{});
                return .{ .track = try self.parseScalarTrack(kn, loop_mode) };
            },
            else => return self.failAt(idx, "expected scalar number, expression string, or .{{ .keys = ... }}", .{}),
        }
    }

    fn parseScalarTrack(self: *Walker, idx: Zoir.Node.Index, loop_mode: kf.LoopMode) WalkError!kf.ScalarTrack {
        const range = switch (idx.get(self.zoir)) {
            .array_literal => |r| r,
            else => return self.failAt(idx, ".keys must be a tuple of keyframes", .{}),
        };
        const keys = try self.arena.alloc(kf.ScalarKey, range.len);
        for (0..range.len) |i| {
            const kidx = range.at(@intCast(i));
            switch (kidx.get(self.zoir)) {
                .array_literal => |kr| {
                    if (kr.len < 2 or kr.len > 3) return self.failAt(kidx, "keyframe tuple must be .{{ time, value [, .ease] }}", .{});
                    keys[i] = .{
                        .time = try self.asFloat(kr.at(0)),
                        .value = try self.asFloat(kr.at(1)),
                        .ease = if (kr.len == 3) try self.parseEase(kr.at(2)) else .linear,
                    };
                },
                else => return self.failAt(kidx, "expected keyframe tuple", .{}),
            }
        }
        return .{ .keys = keys, .loop = loop_mode };
    }

    fn parseVec3Val(self: *Walker, idx: Zoir.Node.Index) WalkError!model.Vec3Val {
        switch (idx.get(self.zoir)) {
            .int_literal, .float_literal => return .{ .constant = try self.asVec3Const(idx) },
            .array_literal => |range| {
                if (range.len != 3) return self.failAt(idx, "expected 3-element vec3 tuple", .{});
                var has_expr = false;
                for (0..3) |ci| {
                    if (range.at(@intCast(ci)).get(self.zoir) == .string_literal) has_expr = true;
                }
                if (!has_expr) return .{ .constant = try self.asVec3Const(idx) };
                var comps: [3][]const u8 = undefined;
                var num_bufs: [3][48]u8 = undefined;
                for (0..3) |ci| {
                    const elem = range.at(@intCast(ci));
                    comps[ci] = switch (elem.get(self.zoir)) {
                        .string_literal => |s| s,
                        else => blk: {
                            const f = try self.asFloat(elem);
                            break :blk std.fmt.bufPrint(&num_bufs[ci], "{d:.6}", .{f}) catch return error.OutOfMemory;
                        },
                    };
                }
                const combined = try std.fmt.allocPrint(self.arena, "[{s}, {s}, {s}]", .{ comps[0], comps[1], comps[2] });
                const e = expr.parse(self.arena, combined) catch |err| {
                    return self.failAt(idx, "expression error ({s}) in vec3 tuple \"{s}\"", .{ @errorName(err), combined });
                };
                return .{ .expr = e };
            },
            .string_literal => |src| {
                const e = expr.parse(self.arena, src) catch |err| {
                    return self.failAt(idx, "expression error ({s}) in \"{s}\"", .{ @errorName(err), src });
                };
                return .{ .expr = e };
            },
            .struct_literal => |st| {
                var keys_node: ?Zoir.Node.Index = null;
                var loop_mode: kf.LoopMode = .loop;
                for (st.names, 0..) |nm, i| {
                    const field_name = nm.get(self.zoir);
                    const val_idx = st.vals.at(@intCast(i));
                    if (std.mem.eql(u8, field_name, "keys")) {
                        keys_node = val_idx;
                    } else if (std.mem.eql(u8, field_name, "loop")) {
                        loop_mode = try self.parseLoopMode(val_idx);
                    } else {
                        return self.failAt(val_idx, "unknown vec3 track field '.{s}'", .{field_name});
                    }
                }
                const kn = keys_node orelse return self.failAt(idx, "vec3 keyframe track missing '.keys'", .{});
                return .{ .track = try self.parseVec3Track(kn, loop_mode) };
            },
            else => return self.failAt(idx, "expected vec3 tuple, expression string, or .{{ .keys = ... }}", .{}),
        }
    }

    fn parseVec3Track(self: *Walker, idx: Zoir.Node.Index, loop_mode: kf.LoopMode) WalkError!kf.Vec3Track {
        const range = switch (idx.get(self.zoir)) {
            .array_literal => |r| r,
            else => return self.failAt(idx, ".keys must be a tuple of keyframes", .{}),
        };
        const keys = try self.arena.alloc(kf.Vec3Key, range.len);
        for (0..range.len) |i| {
            const kidx = range.at(@intCast(i));
            switch (kidx.get(self.zoir)) {
                .array_literal => |kr| {
                    if (kr.len < 2 or kr.len > 3) return self.failAt(kidx, "vec3 keyframe must be .{{ time, .{{x,y,z}} [, .ease] }}", .{});
                    keys[i] = .{
                        .time = try self.asFloat(kr.at(0)),
                        .value = try self.asVec3Const(kr.at(1)),
                        .ease = if (kr.len == 3) try self.parseEase(kr.at(2)) else .linear,
                    };
                },
                else => return self.failAt(kidx, "expected keyframe tuple", .{}),
            }
        }
        return .{ .keys = keys, .loop = loop_mode };
    }

    fn parsePatternKind(self: *Walker, idx: Zoir.Node.Index) WalkError!model.PatternKind {
        const name = try self.asEnumName(idx);
        const map = std.StaticStringMap(model.PatternKind).initComptime(.{
            .{ "solid", .solid },
            .{ "wood", .wood },
            .{ "brushed_metal", .brushed_metal },
            .{ "metal", .brushed_metal },
            .{ "hull_panel", .hull_panel },
            .{ "hull", .hull_panel },
            .{ "fabric", .fabric },
            .{ "rug", .rug },
            .{ "grid", .grid },
            .{ "checker", .checker },
            .{ "hazard", .hazard },
            .{ "foliage", .foliage },
            .{ "facade_bazaar", .facade_bazaar },
            .{ "bazaar", .facade_bazaar },
            .{ "facade_hab", .facade_hab },
            .{ "hab", .facade_hab },
            .{ "facade_guild", .facade_guild },
            .{ "guild", .facade_guild },
            .{ "facade_industrial", .facade_industrial },
            .{ "industrial", .facade_industrial },
            .{ "facade_warehouse", .facade_warehouse },
            .{ "warehouse", .facade_warehouse },
            .{ "facade_neon", .facade_neon },
            .{ "neon", .facade_neon },
            .{ "city_plaza", .city_plaza },
            .{ "plaza", .city_plaza },
            .{ "facade_dome", .facade_dome },
            .{ "dome", .facade_dome },
            .{ "mirror", .mirror },
        });
        return map.get(name) orelse self.failAt(idx, "unknown material pattern '.{s}'", .{name});
    }

    fn parseMaterials(self: *Walker, idx: Zoir.Node.Index) WalkError!void {
        switch (idx.get(self.zoir)) {
            .empty_literal => return,
            .struct_literal => |st| {
                for (st.names, 0..) |nm, i| {
                    const mat_name = try self.arena.dupe(u8, nm.get(self.zoir));
                    const val_idx = st.vals.at(@intCast(i));
                    var mat = model.Material{ .name = mat_name };
                    switch (val_idx.get(self.zoir)) {
                        .empty_literal => {},
                        .struct_literal => |mst| {
                            for (mst.names, 0..) |mnm, j| {
                                const fnm = mnm.get(self.zoir);
                                const fv = mst.vals.at(@intCast(j));
                                if (std.mem.eql(u8, fnm, "albedo") or std.mem.eql(u8, fnm, "color")) {
                                    mat.albedo = try self.parseVec3Val(fv);
                                } else if (std.mem.eql(u8, fnm, "roughness")) {
                                    mat.roughness = try self.parseScalarVal(fv);
                                } else if (std.mem.eql(u8, fnm, "metallic")) {
                                    mat.metallic = try self.parseScalarVal(fv);
                                } else if (std.mem.eql(u8, fnm, "emission")) {
                                    mat.emission = try self.parseVec3Val(fv);
                                } else if (std.mem.eql(u8, fnm, "pattern")) {
                                    mat.pattern = try self.parsePatternKind(fv);
                                } else if (std.mem.eql(u8, fnm, "pattern_scale")) {
                                    mat.pattern_scale = try self.asFloat(fv);
                                } else if (std.mem.eql(u8, fnm, "pattern_strength")) {
                                    mat.pattern_strength = try self.asFloat(fv);
                                } else if (std.mem.eql(u8, fnm, "sheen")) {
                                    mat.sheen = try self.asFloat(fv);
                                } else if (std.mem.eql(u8, fnm, "transmission") or std.mem.eql(u8, fnm, "transparency") or std.mem.eql(u8, fnm, "glass")) {
                                    mat.transmission = try self.asFloat(fv);
                                } else if (std.mem.eql(u8, fnm, "ior")) {
                                    mat.ior = try self.asFloat(fv);
                                } else if (std.mem.eql(u8, fnm, "clearcoat") or std.mem.eql(u8, fnm, "coat")) {
                                    mat.clearcoat = try self.asFloat(fv);
                                } else if (std.mem.eql(u8, fnm, "clearcoat_roughness") or std.mem.eql(u8, fnm, "coat_roughness")) {
                                    mat.clearcoat_roughness = try self.asFloat(fv);
                                } else if (std.mem.eql(u8, fnm, "checker")) {
                                    mat.pattern = .checker;
                                    mat.pattern_strength = try self.asFloat(fv);
                                } else {
                                    return self.failAt(fv, "unknown material field '.{s}'", .{fnm});
                                }
                            }
                        },
                        else => return self.failAt(val_idx, "material '.{s}' must be a struct", .{mat_name}),
                    }
                    try self.materials.append(self.arena, mat);
                }
            },
            else => return self.failAt(idx, ".materials must be a struct", .{}),
        }
    }

    fn lookupMaterial(self: *Walker, idx: Zoir.Node.Index) WalkError!u32 {
        const name = try self.asEnumName(idx);
        for (self.materials.items, 0..) |mat, i| {
            if (std.mem.eql(u8, mat.name, name)) return @intCast(i);
        }
        return self.failAt(idx, "unknown material '.{s}'", .{name});
    }

    fn parseShape(self: *Walker, idx: Zoir.Node.Index) WalkError!model.Shape {
        const st = switch (idx.get(self.zoir)) {
            .struct_literal => |s| s,
            else => return self.failAt(idx, ".shape must be a tagged struct like .{{ .bevel_box = ... }}", .{}),
        };
        if (st.names.len != 1) return self.failAt(idx, ".shape must have exactly one shape tag", .{});
        const tag = st.names[0].get(self.zoir);
        const body_idx = st.vals.at(0);

        if (std.mem.eql(u8, tag, "box")) {
            var size = m.Vec3.init(0.25, 0.25, 0.25);
            var ao_bot: f32 = 0.88;
            if (body_idx.get(self.zoir) == .struct_literal) {
                const bst = body_idx.get(self.zoir).struct_literal;
                for (bst.names, 0..) |nm, i| {
                    const fnm = nm.get(self.zoir);
                    const fv = bst.vals.at(@intCast(i));
                    if (std.mem.eql(u8, fnm, "size") or std.mem.eql(u8, fnm, "b")) {
                        size = try self.asVec3Const(fv);
                    } else if (std.mem.eql(u8, fnm, "dim")) {
                        size = (try self.asVec3Const(fv)).scale(0.5);
                    } else if (std.mem.eql(u8, fnm, "ao_bottom")) {
                        ao_bot = try self.asFloat(fv);
                    } else return self.failAt(fv, "unknown box field '.{s}'", .{fnm});
                }
            } else {
                size = try self.asVec3Const(body_idx);
            }
            return .{ .box = .{ .size = size, .ao_bottom = ao_bot } };
        } else if (std.mem.eql(u8, tag, "bevel_box") or std.mem.eql(u8, tag, "round_box")) {
            var size = m.Vec3.init(0.25, 0.25, 0.25);
            var bevel: f32 = 0.015;
            var ao_bot: f32 = 0.88;
            const bst = switch (body_idx.get(self.zoir)) {
                .struct_literal => |s| s,
                else => return self.failAt(body_idx, "{s} requires struct .{{ .dim/.size = ..., .bevel/.r = ... }}", .{tag}),
            };
            for (bst.names, 0..) |nm, i| {
                const fnm = nm.get(self.zoir);
                const fv = bst.vals.at(@intCast(i));
                if (std.mem.eql(u8, fnm, "size") or std.mem.eql(u8, fnm, "b")) {
                    size = try self.asVec3Const(fv);
                } else if (std.mem.eql(u8, fnm, "dim")) {
                    size = (try self.asVec3Const(fv)).scale(0.5);
                } else if (std.mem.eql(u8, fnm, "bevel") or std.mem.eql(u8, fnm, "r") or std.mem.eql(u8, fnm, "radius")) {
                    bevel = try self.asFloat(fv);
                } else if (std.mem.eql(u8, fnm, "ao_bottom")) {
                    ao_bot = try self.asFloat(fv);
                } else return self.failAt(fv, "unknown {s} field '.{s}'", .{ tag, fnm });
            }
            return .{ .bevel_box = .{ .size = size, .bevel = bevel, .ao_bottom = ao_bot } };
        } else if (std.mem.eql(u8, tag, "wedge")) {
            var size = m.Vec3.init(0.25, 0.15, 0.25);
            var ao_bot: f32 = 0.88;
            if (body_idx.get(self.zoir) == .struct_literal) {
                const bst = body_idx.get(self.zoir).struct_literal;
                for (bst.names, 0..) |nm, i| {
                    const fnm = nm.get(self.zoir);
                    const fv = bst.vals.at(@intCast(i));
                    if (std.mem.eql(u8, fnm, "size")) {
                        size = try self.asVec3Const(fv);
                    } else if (std.mem.eql(u8, fnm, "dim")) {
                        size = (try self.asVec3Const(fv)).scale(0.5);
                    } else if (std.mem.eql(u8, fnm, "ao_bottom")) {
                        ao_bot = try self.asFloat(fv);
                    } else return self.failAt(fv, "unknown wedge field '.{s}'", .{fnm});
                }
            } else {
                size = try self.asVec3Const(body_idx);
            }
            return .{ .wedge = .{ .size = size, .ao_bottom = ao_bot } };
        } else if (std.mem.eql(u8, tag, "cylinder") or std.mem.eql(u8, tag, "frustum")) {
            var r_bot: f32 = 0.15;
            var r_top: f32 = 0.15;
            var h: f32 = 0.30;
            var sides: u16 = 14;
            var cup_wall: f32 = 0.0;
            var ao_bot: f32 = 0.86;
            const bst = switch (body_idx.get(self.zoir)) {
                .struct_literal => |s| s,
                else => return self.failAt(body_idx, "cylinder requires struct", .{}),
            };
            for (bst.names, 0..) |nm, i| {
                const fnm = nm.get(self.zoir);
                const fv = bst.vals.at(@intCast(i));
                if (std.mem.eql(u8, fnm, "r") or std.mem.eql(u8, fnm, "radius")) {
                    const r = try self.asFloat(fv);
                    r_bot = r;
                    r_top = r;
                } else if (std.mem.eql(u8, fnm, "r_bottom") or std.mem.eql(u8, fnm, "r1")) {
                    r_bot = try self.asFloat(fv);
                } else if (std.mem.eql(u8, fnm, "r_top") or std.mem.eql(u8, fnm, "r2")) {
                    r_top = try self.asFloat(fv);
                } else if (std.mem.eql(u8, fnm, "h") or std.mem.eql(u8, fnm, "height")) {
                    h = try self.asFloat(fv);
                } else if (std.mem.eql(u8, fnm, "sides")) {
                    sides = @intFromFloat(m.clamp(try self.asFloat(fv), 4, 64));
                } else if (std.mem.eql(u8, fnm, "cup_wall") or std.mem.eql(u8, fnm, "wall")) {
                    cup_wall = try self.asFloat(fv);
                } else if (std.mem.eql(u8, fnm, "ao_bottom")) {
                    ao_bot = try self.asFloat(fv);
                } else return self.failAt(fv, "unknown cylinder field '.{s}'", .{fnm});
            }
            return .{ .cylinder = .{
                .r_bottom = r_bot,
                .r_top = r_top,
                .h = h,
                .sides = sides,
                .cup_wall = cup_wall,
                .ao_bottom = ao_bot,
            } };
        } else if (std.mem.eql(u8, tag, "sphere") or std.mem.eql(u8, tag, "ellipsoid")) {
            var radii = m.Vec3.init(0.20, 0.20, 0.20);
            var rings: u16 = 8;
            var sectors: u16 = 14;
            if (body_idx.get(self.zoir) == .struct_literal) {
                const bst = body_idx.get(self.zoir).struct_literal;
                for (bst.names, 0..) |nm, i| {
                    const fnm = nm.get(self.zoir);
                    const fv = bst.vals.at(@intCast(i));
                    if (std.mem.eql(u8, fnm, "r") or std.mem.eql(u8, fnm, "radii") or std.mem.eql(u8, fnm, "radius")) {
                        radii = try self.asVec3Const(fv);
                    } else if (std.mem.eql(u8, fnm, "rings")) {
                        rings = @intFromFloat(m.clamp(try self.asFloat(fv), 4, 32));
                    } else if (std.mem.eql(u8, fnm, "sectors")) {
                        sectors = @intFromFloat(m.clamp(try self.asFloat(fv), 6, 48));
                    } else return self.failAt(fv, "unknown sphere field '.{s}'", .{fnm});
                }
            } else {
                radii = try self.asVec3Const(body_idx);
            }
            return .{ .sphere = .{ .radii = radii, .rings = rings, .sectors = sectors } };
        } else if (std.mem.eql(u8, tag, "torus")) {
            var major: f32 = 0.25;
            var minor: f32 = 0.04;
            var arc_deg: f32 = 360.0;
            var sides: u16 = 18;
            var tube_sides: u16 = 8;
            const bst = switch (body_idx.get(self.zoir)) {
                .struct_literal => |s| s,
                else => return self.failAt(body_idx, "torus requires struct", .{}),
            };
            for (bst.names, 0..) |nm, i| {
                const fnm = nm.get(self.zoir);
                const fv = bst.vals.at(@intCast(i));
                if (std.mem.eql(u8, fnm, "major") or std.mem.eql(u8, fnm, "R")) {
                    major = try self.asFloat(fv);
                } else if (std.mem.eql(u8, fnm, "minor") or std.mem.eql(u8, fnm, "r")) {
                    minor = try self.asFloat(fv);
                } else if (std.mem.eql(u8, fnm, "arc") or std.mem.eql(u8, fnm, "arc_deg")) {
                    arc_deg = try self.asFloat(fv);
                } else if (std.mem.eql(u8, fnm, "sides")) {
                    sides = @intFromFloat(m.clamp(try self.asFloat(fv), 4, 64));
                } else if (std.mem.eql(u8, fnm, "tube_sides")) {
                    tube_sides = @intFromFloat(m.clamp(try self.asFloat(fv), 4, 32));
                } else return self.failAt(fv, "unknown torus field '.{s}'", .{fnm});
            }
            return .{ .torus = .{ .major = major, .minor = minor, .arc_deg = arc_deg, .sides = sides, .tube_sides = tube_sides } };
        } else if (std.mem.eql(u8, tag, "tube")) {
            var pts: []const m.Vec3 = &.{};
            var r: f32 = 0.010;
            var sides: u16 = 6;
            const bst = switch (body_idx.get(self.zoir)) {
                .struct_literal => |s| s,
                else => return self.failAt(body_idx, "tube requires struct .{{ .points = ..., .r = ... }}", .{}),
            };
            for (bst.names, 0..) |nm, i| {
                const fnm = nm.get(self.zoir);
                const fv = bst.vals.at(@intCast(i));
                if (std.mem.eql(u8, fnm, "points")) {
                    const pr = switch (fv.get(self.zoir)) {
                        .array_literal => |ar| ar,
                        else => return self.failAt(fv, ".points must be a tuple of vec3s", .{}),
                    };
                    const arr = try self.arena.alloc(m.Vec3, pr.len);
                    for (0..pr.len) |pi| {
                        arr[pi] = try self.asVec3Const(pr.at(@intCast(pi)));
                    }
                    pts = arr;
                } else if (std.mem.eql(u8, fnm, "r") or std.mem.eql(u8, fnm, "radius")) {
                    r = try self.asFloat(fv);
                } else if (std.mem.eql(u8, fnm, "sides")) {
                    sides = @intFromFloat(m.clamp(try self.asFloat(fv), 4, 24));
                } else return self.failAt(fv, "unknown tube field '.{s}'", .{fnm});
            }
            return .{ .tube = .{ .points = pts, .r = r, .sides = sides } };
        } else if (std.mem.eql(u8, tag, "nozzle_ring")) {
            var ring_r: f32 = 3.0;
            var count: u16 = 24;
            var r_bottom: f32 = 0.14;
            var r_top: f32 = 0.22;
            var h: f32 = 1.0;
            var cup_wall: f32 = 0.04;
            var cant_deg: f32 = -14.0;
            var sides: u16 = 8;
            var ao_bottom: f32 = 0.72;
            const bst = switch (body_idx.get(self.zoir)) {
                .struct_literal => |s| s,
                else => return self.failAt(body_idx, "nozzle_ring requires struct", .{}),
            };
            for (bst.names, 0..) |nm, i| {
                const fnm = nm.get(self.zoir);
                const fv = bst.vals.at(@intCast(i));
                if (std.mem.eql(u8, fnm, "ring_r") or std.mem.eql(u8, fnm, "R")) {
                    ring_r = try self.asFloat(fv);
                } else if (std.mem.eql(u8, fnm, "count") or std.mem.eql(u8, fnm, "n")) {
                    count = @intFromFloat(m.clamp(try self.asFloat(fv), 3, 64));
                } else if (std.mem.eql(u8, fnm, "r") or std.mem.eql(u8, fnm, "radius")) {
                    const rv = try self.asFloat(fv);
                    r_bottom = rv;
                    r_top = rv;
                } else if (std.mem.eql(u8, fnm, "r_bottom") or std.mem.eql(u8, fnm, "rb")) {
                    r_bottom = try self.asFloat(fv);
                } else if (std.mem.eql(u8, fnm, "r_top") or std.mem.eql(u8, fnm, "rt")) {
                    r_top = try self.asFloat(fv);
                } else if (std.mem.eql(u8, fnm, "h") or std.mem.eql(u8, fnm, "height")) {
                    h = try self.asFloat(fv);
                } else if (std.mem.eql(u8, fnm, "cup_wall") or std.mem.eql(u8, fnm, "wall")) {
                    cup_wall = try self.asFloat(fv);
                } else if (std.mem.eql(u8, fnm, "cant_deg") or std.mem.eql(u8, fnm, "cant")) {
                    cant_deg = try self.asFloat(fv);
                } else if (std.mem.eql(u8, fnm, "sides")) {
                    sides = @intFromFloat(m.clamp(try self.asFloat(fv), 5, 24));
                } else if (std.mem.eql(u8, fnm, "ao_bottom")) {
                    ao_bottom = try self.asFloat(fv);
                } else return self.failAt(fv, "unknown nozzle_ring field '.{s}'", .{fnm});
            }
            return .{ .nozzle_ring = .{
                .ring_r = ring_r,
                .count = count,
                .r_bottom = r_bottom,
                .r_top = r_top,
                .h = h,
                .cup_wall = cup_wall,
                .cant_deg = cant_deg,
                .sides = sides,
                .ao_bottom = ao_bottom,
            } };
        }

        return self.failAt(idx, "unknown shape '.{s}'", .{tag});
    }

    fn parseScreenTheme(self: *Walker, fv: Zoir.Node.Index) WalkError!model.ScreenTheme {
        const tn = try self.asEnumName(fv);
        const tmap = std.StaticStringMap(model.ScreenTheme).initComptime(.{
            .{ "amber", .amber },
            .{ "green", .green },
            .{ "cyan", .cyan },
            .{ "paper", .paper },
            .{ "bot", .bot },
            .{ "nixie", .nixie },
            .{ "plaque", .plaque },
        });
        return tmap.get(tn) orelse self.failAt(fv, "unknown screen theme '.{s}'", .{tn});
    }

    fn parseStringLines(self: *Walker, fv: Zoir.Node.Index) WalkError![]const []const u8 {
        const lr = switch (fv.get(self.zoir)) {
            .array_literal => |ar| ar,
            .empty_literal => return &.{},
            else => return self.failAt(fv, ".lines must be a tuple of strings", .{}),
        };
        const lines = try self.arena.alloc([]const u8, lr.len);
        for (0..lr.len) |li| {
            lines[li] = try self.asString(lr.at(@intCast(li)));
        }
        return lines;
    }

    fn parseScreenStates(self: *Walker, idx: Zoir.Node.Index) WalkError![]const model.ScreenStateSpec {
        switch (idx.get(self.zoir)) {
            .empty_literal => return &.{},
            .array_literal => |range| {
                const list = try self.arena.alloc(model.ScreenStateSpec, range.len);
                for (0..range.len) |i| {
                    const sidx = range.at(@intCast(i));
                    const st = switch (sidx.get(self.zoir)) {
                        .struct_literal => |s| s,
                        else => return self.failAt(sidx, "screen state must be a struct", .{}),
                    };
                    var ss = model.ScreenStateSpec{};
                    for (st.names, 0..) |nm, j| {
                        const fnm = nm.get(self.zoir);
                        const fv = st.vals.at(@intCast(j));
                        if (std.mem.eql(u8, fnm, "when") or std.mem.eql(u8, fnm, "requires")) {
                            ss.when = try self.arena.dupe(u8, try self.asEnumName(fv));
                        } else if (std.mem.eql(u8, fnm, "theme")) {
                            ss.theme = try self.parseScreenTheme(fv);
                        } else if (std.mem.eql(u8, fnm, "title")) {
                            ss.title = try self.asString(fv);
                        } else if (std.mem.eql(u8, fnm, "lines")) {
                            ss.lines = try self.parseStringLines(fv);
                        } else {
                            return self.failAt(fv, "unknown screen state field '.{s}'", .{fnm});
                        }
                    }
                    list[i] = ss;
                }
                return list;
            },
            else => return self.failAt(idx, ".states must be a tuple of state structs", .{}),
        }
    }

    fn parseScreen(self: *Walker, idx: Zoir.Node.Index) WalkError!model.ScreenSpec {
        const st = switch (idx.get(self.zoir)) {
            .struct_literal => |s| s,
            else => return self.failAt(idx, ".screen must be a struct", .{}),
        };
        var sc = model.ScreenSpec{};
        for (st.names, 0..) |nm, i| {
            const fnm = nm.get(self.zoir);
            const fv = st.vals.at(@intCast(i));
            if (std.mem.eql(u8, fnm, "size") or std.mem.eql(u8, fnm, "dim")) {
                sc.size = try self.asVec2Const(fv);
            } else if (std.mem.eql(u8, fnm, "theme")) {
                sc.theme = try self.parseScreenTheme(fv);
            } else if (std.mem.eql(u8, fnm, "mode")) {
                const mn = try self.asEnumName(fv);
                const mmap = std.StaticStringMap(model.ScreenMode).initComptime(.{
                    .{ "terminal", .terminal },
                    .{ "telemetry", .telemetry },
                    .{ "oscilloscope", .oscilloscope },
                    .{ "radar", .radar },
                    .{ "bot_face", .bot_face },
                    .{ "clock", .clock },
                    .{ "label", .label },
                });
                sc.mode = mmap.get(mn) orelse return self.failAt(fv, "unknown screen mode '.{s}'", .{mn});
            } else if (std.mem.eql(u8, fnm, "title")) {
                sc.title = try self.asString(fv);
            } else if (std.mem.eql(u8, fnm, "lines")) {
                sc.lines = try self.parseStringLines(fv);
            } else if (std.mem.eql(u8, fnm, "font_scale")) {
                sc.font_scale = try self.asFloat(fv);
            } else if (std.mem.eql(u8, fnm, "states")) {
                sc.states = try self.parseScreenStates(fv);
            } else {
                return self.failAt(fv, "unknown screen field '.{s}'", .{fnm});
            }
        }
        return sc;
    }

    fn parseShadow(self: *Walker, idx: Zoir.Node.Index) WalkError!model.ContactShadow {
        const st = switch (idx.get(self.zoir)) {
            .struct_literal => |s| s,
            else => return self.failAt(idx, ".shadow must be a struct", .{}),
        };
        var sh = model.ContactShadow{};
        for (st.names, 0..) |nm, i| {
            const fnm = nm.get(self.zoir);
            const fv = st.vals.at(@intCast(i));
            if (std.mem.eql(u8, fnm, "size")) {
                sh.size = try self.asVec2Const(fv);
            } else if (std.mem.eql(u8, fnm, "dim")) {
                sh.size = (try self.asVec2Const(fv)).scale(0.5);
            } else if (std.mem.eql(u8, fnm, "offset")) {
                sh.offset = try self.asVec3Const(fv);
            } else if (std.mem.eql(u8, fnm, "opacity")) {
                sh.opacity = try self.asFloat(fv);
            } else if (std.mem.eql(u8, fnm, "corner") or std.mem.eql(u8, fnm, "corner_ratio")) {
                sh.corner_ratio = try self.asFloat(fv);
            } else {
                return self.failAt(fv, "unknown shadow field '.{s}'", .{fnm});
            }
        }
        return sh;
    }

    fn parseGlow(self: *Walker, idx: Zoir.Node.Index) WalkError!model.GlowSprite {
        const st = switch (idx.get(self.zoir)) {
            .struct_literal => |s| s,
            else => return self.failAt(idx, ".glow must be a struct", .{}),
        };
        var gl = model.GlowSprite{};
        for (st.names, 0..) |nm, i| {
            const fnm = nm.get(self.zoir);
            const fv = st.vals.at(@intCast(i));
            if (std.mem.eql(u8, fnm, "r") or std.mem.eql(u8, fnm, "radius")) {
                gl.radius = try self.asFloat(fv);
            } else if (std.mem.eql(u8, fnm, "offset")) {
                gl.offset = try self.asVec3Const(fv);
            } else if (std.mem.eql(u8, fnm, "color")) {
                gl.color = try self.parseVec3Val(fv);
            } else if (std.mem.eql(u8, fnm, "intensity")) {
                gl.intensity = try self.parseScalarVal(fv);
            } else {
                return self.failAt(fv, "unknown glow field '.{s}'", .{fnm});
            }
        }
        return gl;
    }

    fn parseRepeat(self: *Walker, idx: Zoir.Node.Index) WalkError!model.RepeatSpec {
        const st = switch (idx.get(self.zoir)) {
            .struct_literal => |s| s,
            else => return self.failAt(idx, ".repeat must be a struct", .{}),
        };
        var rep = model.RepeatSpec{};
        for (st.names, 0..) |nm, i| {
            const fnm = nm.get(self.zoir);
            const fv = st.vals.at(@intCast(i));
            if (std.mem.eql(u8, fnm, "count")) {
                rep.count = @intFromFloat(m.clamp(try self.asFloat(fv), 1, 512));
            } else if (std.mem.eql(u8, fnm, "step")) {
                rep.step = try self.asVec3Const(fv);
            } else if (std.mem.eql(u8, fnm, "rot_step")) {
                rep.rot_step = try self.asVec3Const(fv);
            } else {
                return self.failAt(fv, "unknown repeat field '.{s}'", .{fnm});
            }
        }
        return rep;
    }

    fn parseNodeList(self: *Walker, idx: Zoir.Node.Index) WalkError![]const model.SceneNode {
        switch (idx.get(self.zoir)) {
            .empty_literal => return &.{},
            .array_literal => |range| {
                const list = try self.arena.alloc(model.SceneNode, range.len);
                for (0..range.len) |i| {
                    list[i] = try self.parseNode(range.at(@intCast(i)));
                }
                return list;
            },
            else => return self.failAt(idx, "expected tuple of scene nodes .{{ ... }}", .{}),
        }
    }

    fn parseNode(self: *Walker, idx: Zoir.Node.Index) WalkError!model.SceneNode {
        const st = switch (idx.get(self.zoir)) {
            .struct_literal => |s| s,
            else => return self.failAt(idx, "node must be a struct .{{ ... }}", .{}),
        };
        var nd = model.SceneNode{};
        for (st.names, 0..) |nm, i| {
            const fnm = nm.get(self.zoir);
            const fv = st.vals.at(@intCast(i));
            if (std.mem.eql(u8, fnm, "name") or std.mem.eql(u8, fnm, "id")) {
                nd.name = try self.asString(fv);
            } else if (std.mem.eql(u8, fnm, "role") or std.mem.eql(u8, fnm, "tag")) {
                nd.role = try self.asEnumName(fv);
                nd.role = try self.arena.dupe(u8, nd.role);
            } else if (std.mem.eql(u8, fnm, "shape")) {
                nd.shape = try self.parseShape(fv);
            } else if (std.mem.eql(u8, fnm, "use") or std.mem.eql(u8, fnm, "prefab")) {
                const pnm = try self.asEnumName(fv);
                nd.use_prefab = try self.arena.dupe(u8, pnm);
            } else if (std.mem.eql(u8, fnm, "material") or std.mem.eql(u8, fnm, "mat")) {
                nd.material = try self.lookupMaterial(fv);
            } else if (std.mem.eql(u8, fnm, "pos")) {
                nd.pos = try self.parseVec3Val(fv);
            } else if (std.mem.eql(u8, fnm, "rot")) {
                nd.rot = try self.parseVec3Val(fv);
            } else if (std.mem.eql(u8, fnm, "scale")) {
                nd.scale = try self.parseVec3Val(fv);
            } else if (std.mem.eql(u8, fnm, "repeat")) {
                nd.repeat = try self.parseRepeat(fv);
            } else if (std.mem.eql(u8, fnm, "screen")) {
                nd.screen = try self.parseScreen(fv);
            } else if (std.mem.eql(u8, fnm, "shadow") or std.mem.eql(u8, fnm, "contact_shadow")) {
                nd.contact_shadow = try self.parseShadow(fv);
            } else if (std.mem.eql(u8, fnm, "glow")) {
                nd.glow = try self.parseGlow(fv);
            } else if (std.mem.eql(u8, fnm, "children")) {
                nd.children = try self.parseNodeList(fv);
            } else {
                return self.failAt(fv, "unknown node field '.{s}'", .{fnm});
            }
        }
        return nd;
    }

    fn parsePrefabs(self: *Walker, idx: Zoir.Node.Index) WalkError![]const model.PrefabDef {
        switch (idx.get(self.zoir)) {
            .empty_literal => return &.{},
            .struct_literal => |st| {
                const list = try self.arena.alloc(model.PrefabDef, st.names.len);
                for (st.names, 0..) |nm, i| {
                    list[i] = .{
                        .name = try self.arena.dupe(u8, nm.get(self.zoir)),
                        .node = try self.parseNode(st.vals.at(@intCast(i))),
                    };
                }
                return list;
            },
            else => return self.failAt(idx, ".prefabs must be a struct mapping names to node definitions", .{}),
        }
    }

    fn parseLights(self: *Walker, idx: Zoir.Node.Index) WalkError![]const model.PointLight {
        switch (idx.get(self.zoir)) {
            .empty_literal => return &.{},
            .array_literal => |range| {
                const list = try self.arena.alloc(model.PointLight, range.len);
                for (0..range.len) |i| {
                    const lidx = range.at(@intCast(i));
                    const st = switch (lidx.get(self.zoir)) {
                        .struct_literal => |s| s,
                        else => return self.failAt(lidx, "light must be a struct", .{}),
                    };
                    var lt = model.PointLight{};
                    for (st.names, 0..) |nm, j| {
                        const fnm = nm.get(self.zoir);
                        const fv = st.vals.at(@intCast(j));
                        if (std.mem.eql(u8, fnm, "name")) {
                            lt.name = try self.asString(fv);
                        } else if (std.mem.eql(u8, fnm, "pos")) {
                            lt.pos = try self.parseVec3Val(fv);
                        } else if (std.mem.eql(u8, fnm, "color")) {
                            lt.color = try self.parseVec3Val(fv);
                        } else if (std.mem.eql(u8, fnm, "intensity")) {
                            lt.intensity = try self.parseScalarVal(fv);
                        } else if (std.mem.eql(u8, fnm, "radius") or std.mem.eql(u8, fnm, "r")) {
                            lt.radius = try self.asFloat(fv);
                        } else {
                            return self.failAt(fv, "unknown light field '.{s}'", .{fnm});
                        }
                    }
                    list[i] = lt;
                }
                return list;
            },
            else => return self.failAt(idx, ".lights must be a tuple of light structs", .{}),
        }
    }

    fn parseCamera(self: *Walker, idx: Zoir.Node.Index) WalkError!cam_mod.CameraSpec {
        const st = switch (idx.get(self.zoir)) {
            .struct_literal => |s| s,
            .empty_literal => return .{},
            else => return self.failAt(idx, ".camera must be a struct", .{}),
        };
        var cam = cam_mod.CameraSpec{};
        var explicit_speed = false;
        for (st.names, 0..) |nm, i| {
            const fnm = nm.get(self.zoir);
            const fv = st.vals.at(@intCast(i));
            if (std.mem.eql(u8, fnm, "mode")) {
                const mn = try self.asEnumName(fv);
                if (std.mem.eql(u8, mn, "seated") or std.mem.eql(u8, mn, "desk") or std.mem.eql(u8, mn, "look")) {
                    cam.mode = .seated;
                } else if (std.mem.eql(u8, mn, "walk") or std.mem.eql(u8, mn, "hallway")) {
                    cam.mode = .walk;
                } else if (std.mem.eql(u8, mn, "orbit")) {
                    cam.mode = .orbit;
                } else if (std.mem.eql(u8, mn, "fly") or std.mem.eql(u8, mn, "roam")) {
                    cam.mode = .fly;
                } else if (std.mem.eql(u8, mn, "vehicle") or std.mem.eql(u8, mn, "skiff")) {
                    cam.mode = .vehicle;
                } else return self.failAt(fv, "unknown camera mode '.{s}'", .{mn});
            } else if (std.mem.eql(u8, fnm, "seat_eye") or std.mem.eql(u8, fnm, "eye") or std.mem.eql(u8, fnm, "pos")) {
                cam.seat_eye = try self.asVec3Const(fv);
            } else if (std.mem.eql(u8, fnm, "target")) {
                cam.target = try self.asVec3Const(fv);
            } else if (std.mem.eql(u8, fnm, "distance")) {
                cam.distance = try self.asFloat(fv);
            } else if (std.mem.eql(u8, fnm, "yaw")) {
                cam.yaw_deg = try self.asFloat(fv);
            } else if (std.mem.eql(u8, fnm, "pitch")) {
                cam.pitch_deg = try self.asFloat(fv);
            } else if (std.mem.eql(u8, fnm, "fov")) {
                cam.fov_deg = try self.asFloat(fv);
            } else if (std.mem.eql(u8, fnm, "far") or std.mem.eql(u8, fnm, "far_plane") or std.mem.eql(u8, fnm, "clip_far")) {
                cam.far = @max(try self.asFloat(fv), 1.0);
            } else if (std.mem.eql(u8, fnm, "walk_speed") or std.mem.eql(u8, fnm, "speed")) {
                cam.walk_speed = @max(try self.asFloat(fv), 0.2);
                explicit_speed = true;
            } else if (std.mem.eql(u8, fnm, "bounds")) {
                const br = switch (fv.get(self.zoir)) {
                    .array_literal => |ar| ar,
                    else => return self.failAt(fv, ".bounds must be a 4-element tuple .{{ min_x, max_x, min_z, max_z }}", .{}),
                };
                if (br.len != 4) return self.failAt(fv, ".bounds must have 4 numbers .{{ min_x, max_x, min_z, max_z }}", .{});
                cam.has_bounds = true;
                cam.bounds_min_x = try self.asFloat(br.at(0));
                cam.bounds_max_x = try self.asFloat(br.at(1));
                cam.bounds_min_z = try self.asFloat(br.at(2));
                cam.bounds_max_z = try self.asFloat(br.at(3));
            } else {
                return self.failAt(fv, "unknown camera field '.{s}'", .{fnm});
            }
        }
        if (cam.mode == .walk and !explicit_speed) {
            cam.walk_speed = 2.4;
        }
        return cam;
    }

    fn parseSpawns(self: *Walker, idx: Zoir.Node.Index, base_cam: cam_mod.CameraSpec) WalkError![]const model.SpawnDef {
        switch (idx.get(self.zoir)) {
            .empty_literal => return &.{},
            .struct_literal => |st| {
                const list = try self.arena.alloc(model.SpawnDef, st.names.len);
                for (st.names, 0..) |nm, i| {
                    const sp_name = try self.arena.dupe(u8, nm.get(self.zoir));
                    const val_idx = st.vals.at(@intCast(i));
                    const sst = switch (val_idx.get(self.zoir)) {
                        .struct_literal => |s| s,
                        else => return self.failAt(val_idx, "spawn '.{s}' must be a struct", .{sp_name}),
                    };
                    var sp = model.SpawnDef{
                        .name = sp_name,
                        .camera = base_cam,
                    };
                    for (sst.names, 0..) |snm, j| {
                        const fnm = snm.get(self.zoir);
                        const fv = sst.vals.at(@intCast(j));
                        if (std.mem.eql(u8, fnm, "mode")) {
                            const mn = try self.asEnumName(fv);
                            if (std.mem.eql(u8, mn, "seated") or std.mem.eql(u8, mn, "desk")) {
                                sp.camera.mode = .seated;
                            } else if (std.mem.eql(u8, mn, "walk") or std.mem.eql(u8, mn, "hallway")) {
                                sp.camera.mode = .walk;
                            } else if (std.mem.eql(u8, mn, "orbit")) {
                                sp.camera.mode = .orbit;
                            } else if (std.mem.eql(u8, mn, "fly") or std.mem.eql(u8, mn, "roam")) {
                                sp.camera.mode = .fly;
                            } else if (std.mem.eql(u8, mn, "vehicle") or std.mem.eql(u8, mn, "skiff")) {
                                sp.camera.mode = .vehicle;
                            } else return self.failAt(fv, "unknown spawn camera mode '.{s}'", .{mn});
                        } else if (std.mem.eql(u8, fnm, "seat_eye") or std.mem.eql(u8, fnm, "eye") or std.mem.eql(u8, fnm, "pos")) {
                            sp.camera.seat_eye = try self.asVec3Const(fv);
                        } else if (std.mem.eql(u8, fnm, "target")) {
                            sp.camera.target = try self.asVec3Const(fv);
                        } else if (std.mem.eql(u8, fnm, "distance")) {
                            sp.camera.distance = try self.asFloat(fv);
                        } else if (std.mem.eql(u8, fnm, "yaw")) {
                            sp.camera.yaw_deg = try self.asFloat(fv);
                        } else if (std.mem.eql(u8, fnm, "pitch")) {
                            sp.camera.pitch_deg = try self.asFloat(fv);
                        } else if (std.mem.eql(u8, fnm, "fov")) {
                            sp.camera.fov_deg = try self.asFloat(fv);
                        } else if (std.mem.eql(u8, fnm, "far") or std.mem.eql(u8, fnm, "far_plane") or std.mem.eql(u8, fnm, "clip_far")) {
                            sp.camera.far = @max(try self.asFloat(fv), 1.0);
                        } else if (std.mem.eql(u8, fnm, "walk_speed") or std.mem.eql(u8, fnm, "speed")) {
                            sp.camera.walk_speed = @max(try self.asFloat(fv), 0.2);
                        } else if (std.mem.eql(u8, fnm, "bounds")) {
                            const br = switch (fv.get(self.zoir)) {
                                .array_literal => |ar| ar,
                                else => return self.failAt(fv, ".bounds must be a 4-element tuple", .{}),
                            };
                            if (br.len != 4) return self.failAt(fv, ".bounds must have 4 numbers", .{});
                            sp.camera.has_bounds = true;
                            sp.camera.bounds_min_x = try self.asFloat(br.at(0));
                            sp.camera.bounds_max_x = try self.asFloat(br.at(1));
                            sp.camera.bounds_min_z = try self.asFloat(br.at(2));
                            sp.camera.bounds_max_z = try self.asFloat(br.at(3));
                        } else if (std.mem.eql(u8, fnm, "entry_from") or std.mem.eql(u8, fnm, "entry_pos")) {
                            sp.has_entry_pose = true;
                            sp.entry_pos = try self.asVec3Const(fv);
                        } else if (std.mem.eql(u8, fnm, "entry_yaw")) {
                            sp.entry_yaw_deg = try self.asFloat(fv);
                        } else if (std.mem.eql(u8, fnm, "entry_pitch")) {
                            sp.entry_pitch_deg = try self.asFloat(fv);
                        } else {
                            return self.failAt(fv, "unknown spawn field '.{s}'", .{fnm});
                        }
                    }
                    if (!sp.has_entry_pose) {
                        sp.entry_yaw_deg = sp.camera.yaw_deg;
                        sp.entry_pitch_deg = sp.camera.pitch_deg;
                    }
                    list[i] = sp;
                }
                return list;
            },
            else => return self.failAt(idx, ".spawns must be a struct mapping spawn names to definitions", .{}),
        }
    }

    fn parseControls(self: *Walker, idx: Zoir.Node.Index) WalkError![]const model.ControlDef {
        switch (idx.get(self.zoir)) {
            .empty_literal => return &.{},
            .array_literal => |range| {
                const list = try self.arena.alloc(model.ControlDef, range.len);
                for (0..range.len) |i| {
                    const cidx = range.at(@intCast(i));
                    const st = switch (cidx.get(self.zoir)) {
                        .struct_literal => |s| s,
                        else => return self.failAt(cidx, "control must be a struct", .{}),
                    };
                    var ctrl = model.ControlDef{};
                    var explicit_kind = false;
                    for (st.names, 0..) |nm, j| {
                        const fnm = nm.get(self.zoir);
                        const fv = st.vals.at(@intCast(j));
                        if (std.mem.eql(u8, fnm, "name") or std.mem.eql(u8, fnm, "id")) {
                            ctrl.name = try self.asString(fv);
                        } else if (std.mem.eql(u8, fnm, "kind")) {
                            explicit_kind = true;
                            const kn = try self.asEnumName(fv);
                            if (std.mem.eql(u8, kn, "portal") or std.mem.eql(u8, kn, "door")) {
                                ctrl.kind = .portal;
                            } else if (std.mem.eql(u8, kn, "computer") or std.mem.eql(u8, kn, "terminal")) {
                                ctrl.kind = .computer;
                            } else if (std.mem.eql(u8, kn, "action") or std.mem.eql(u8, kn, "tech") or std.mem.eql(u8, kn, "switch")) {
                                ctrl.kind = .action;
                            } else if (std.mem.eql(u8, kn, "summon") or std.mem.eql(u8, kn, "addon") or std.mem.eql(u8, kn, "call")) {
                                ctrl.kind = .summon;
                            } else {
                                return self.failAt(fv, "unknown control kind '.{s}'", .{kn});
                            }
                        } else if (std.mem.eql(u8, fnm, "scope")) {
                            ctrl.scope = try self.arena.dupe(u8, try self.asEnumName(fv));
                        } else if (std.mem.eql(u8, fnm, "label")) {
                            ctrl.label = try self.asString(fv);
                        } else if (std.mem.eql(u8, fnm, "prompt") or std.mem.eql(u8, fnm, "action")) {
                            ctrl.prompt = try self.asString(fv);
                        } else if (std.mem.eql(u8, fnm, "instructions") or std.mem.eql(u8, fnm, "guide") or std.mem.eql(u8, fnm, "help")) {
                            ctrl.instructions = try self.asString(fv);
                        } else if (std.mem.eql(u8, fnm, "pos")) {
                            ctrl.pos = try self.asVec3Const(fv);
                        } else if (std.mem.eql(u8, fnm, "card_offset")) {
                            ctrl.card_offset = try self.asVec2Const(fv);
                        } else if (std.mem.eql(u8, fnm, "normal")) {
                            ctrl.normal = try self.asVec3Const(fv);
                        } else if (std.mem.eql(u8, fnm, "max_distance") or std.mem.eql(u8, fnm, "range")) {
                            ctrl.max_distance = @max(try self.asFloat(fv), 0.3);
                        } else if (std.mem.eql(u8, fnm, "requires") or std.mem.eql(u8, fnm, "when")) {
                            ctrl.requires = try self.arena.dupe(u8, try self.asEnumName(fv));
                        } else if (std.mem.eql(u8, fnm, "locked_label")) {
                            ctrl.locked_label = try self.asString(fv);
                        } else if (std.mem.eql(u8, fnm, "locked_prompt")) {
                            ctrl.locked_prompt = try self.asString(fv);
                        } else if (std.mem.eql(u8, fnm, "locked_hint")) {
                            ctrl.locked_hint = try self.asString(fv);
                        } else if (std.mem.eql(u8, fnm, "locked_computer")) {
                            ctrl.locked_computer = try self.arena.dupe(u8, try self.asEnumName(fv));
                        } else if (std.mem.eql(u8, fnm, "target_scene") or std.mem.eql(u8, fnm, "scene") or std.mem.eql(u8, fnm, "load")) {
                            ctrl.target_scene = try self.asString(fv);
                        } else if (std.mem.eql(u8, fnm, "target_spawn") or std.mem.eql(u8, fnm, "spawn")) {
                            const sp_nm = try self.asEnumName(fv);
                            ctrl.target_spawn = try self.arena.dupe(u8, sp_nm);
                        } else if (std.mem.eql(u8, fnm, "target_computer") or std.mem.eql(u8, fnm, "computer") or std.mem.eql(u8, fnm, "terminal")) {
                            const cp_nm = try self.asEnumName(fv);
                            ctrl.target_computer = try self.arena.dupe(u8, cp_nm);
                        } else if (std.mem.eql(u8, fnm, "addon") or std.mem.eql(u8, fnm, "summon")) {
                            ctrl.addon = try self.arena.dupe(u8, try self.asEnumName(fv));
                        } else if (std.mem.eql(u8, fnm, "set_var") or std.mem.eql(u8, fnm, "set")) {
                            ctrl.set_var = try self.arena.dupe(u8, try self.asEnumName(fv));
                        } else if (std.mem.eql(u8, fnm, "set_value") or std.mem.eql(u8, fnm, "value")) {
                            ctrl.set_value = try self.asFloat(fv);
                        } else if (std.mem.eql(u8, fnm, "toggle_var") or std.mem.eql(u8, fnm, "toggle")) {
                            ctrl.toggle_var = try self.arena.dupe(u8, try self.asEnumName(fv));
                        } else if (std.mem.eql(u8, fnm, "runtime") or std.mem.eql(u8, fnm, "session_only")) {
                            ctrl.runtime = try self.asBool(fv);
                        } else if (std.mem.eql(u8, fnm, "default_on")) {
                            ctrl.default_value = if (try self.asBool(fv)) 1.0 else 0.0;
                        } else if (std.mem.eql(u8, fnm, "default_value")) {
                            ctrl.default_value = try self.asFloat(fv);
                        } else if (std.mem.eql(u8, fnm, "off_label")) {
                            ctrl.off_label = try self.asString(fv);
                        } else if (std.mem.eql(u8, fnm, "on_label")) {
                            ctrl.on_label = try self.asString(fv);
                        } else if (std.mem.eql(u8, fnm, "off_prompt") or std.mem.eql(u8, fnm, "prompt_off")) {
                            ctrl.off_prompt = try self.asString(fv);
                        } else if (std.mem.eql(u8, fnm, "hint")) {
                            ctrl.hint = try self.asString(fv);
                        } else if (std.mem.eql(u8, fnm, "done_label")) {
                            ctrl.done_label = try self.asString(fv);
                        } else if (std.mem.eql(u8, fnm, "done_prompt")) {
                            ctrl.done_prompt = try self.asString(fv);
                        } else if (std.mem.eql(u8, fnm, "done_badge")) {
                            ctrl.done_badge = try self.asString(fv);
                        } else if (std.mem.eql(u8, fnm, "toast")) {
                            ctrl.toast = try self.asString(fv);
                        } else if (std.mem.eql(u8, fnm, "toast_on")) {
                            ctrl.toast_on = try self.asString(fv);
                        } else if (std.mem.eql(u8, fnm, "toast_off")) {
                            ctrl.toast_off = try self.asString(fv);
                        } else if (std.mem.eql(u8, fnm, "cutscene_cam_pos") or std.mem.eql(u8, fnm, "transition_pos")) {
                            ctrl.has_cutscene_cam = true;
                            ctrl.cutscene_cam_pos = try self.asVec3Const(fv);
                        } else if (std.mem.eql(u8, fnm, "cutscene_cam_target") or std.mem.eql(u8, fnm, "transition_target")) {
                            ctrl.has_cutscene_cam = true;
                            ctrl.cutscene_cam_target = try self.asVec3Const(fv);
                        } else if (std.mem.eql(u8, fnm, "cutscene_fov") or std.mem.eql(u8, fnm, "transition_fov")) {
                            ctrl.cutscene_fov_deg = try self.asFloat(fv);
                        } else if (std.mem.eql(u8, fnm, "cutscene_title") or std.mem.eql(u8, fnm, "transition_title")) {
                            ctrl.cutscene_title = try self.asString(fv);
                        } else if (std.mem.eql(u8, fnm, "cutscene_subtitle") or std.mem.eql(u8, fnm, "transition_subtitle")) {
                            ctrl.cutscene_subtitle = try self.asString(fv);
                        } else {
                            return self.failAt(fv, "unknown control field '.{s}'", .{fnm});
                        }
                    }
                    if (!explicit_kind) {
                        if (ctrl.addon.len > 0) {
                            ctrl.kind = .summon;
                        } else if (ctrl.target_scene.len > 0) {
                            ctrl.kind = .portal;
                        } else if (ctrl.target_computer.len > 0) {
                            ctrl.kind = .computer;
                        } else if (ctrl.set_var.len > 0 or ctrl.toggle_var.len > 0) {
                            ctrl.kind = .action;
                        }
                    }
                    list[i] = ctrl;
                }
                return list;
            },
            else => return self.failAt(idx, ".controls must be a tuple of control structs", .{}),
        }
    }

    fn parseWalkRect(self: *Walker, idx: Zoir.Node.Index) WalkError!model.WalkRect {
        const br = switch (idx.get(self.zoir)) {
            .array_literal => |ar| ar,
            else => return self.failAt(idx, "walkable rect must be a tuple .{{ min_x, max_x, min_z, max_z [, y] }}", .{}),
        };
        if (br.len != 4 and br.len != 5 and br.len != 7) {
            return self.failAt(idx, "walkable rect must have 4, 5, or 7 numbers", .{});
        }
        var r = model.WalkRect{
            .min_x = try self.asFloat(br.at(0)),
            .max_x = try self.asFloat(br.at(1)),
            .min_z = try self.asFloat(br.at(2)),
            .max_z = try self.asFloat(br.at(3)),
        };
        if (br.len == 5) {
            const fy = try self.asFloat(br.at(4));
            r.y0 = fy;
            r.y1 = fy;
            r.ramp_axis = 0;
        } else if (br.len == 7) {
            r.y0 = try self.asFloat(br.at(4));
            r.y1 = try self.asFloat(br.at(5));
            const ax_f = try self.asFloat(br.at(6));
            r.ramp_axis = if (ax_f >= 1.5) 2 else if (ax_f >= 0.5) 1 else 0;
        }
        return r;
    }

    fn parseWalkable(self: *Walker, idx: Zoir.Node.Index) WalkError![]const model.WalkRect {
        switch (idx.get(self.zoir)) {
            .empty_literal => return &.{},
            .array_literal => |range| {
                const list = try self.arena.alloc(model.WalkRect, range.len);
                for (0..range.len) |i| list[i] = try self.parseWalkRect(range.at(@intCast(i)));
                return list;
            },
            else => return self.failAt(idx, ".walkable must be a tuple of .{{ min_x, max_x, min_z, max_z }} rects", .{}),
        }
    }

    fn parseAddons(self: *Walker, idx: Zoir.Node.Index) WalkError![]const model.AddonLink {
        switch (idx.get(self.zoir)) {
            .empty_literal => return &.{},
            .array_literal => |range| {
                const list = try self.arena.alloc(model.AddonLink, range.len);
                for (0..range.len) |i| {
                    const aidx = range.at(@intCast(i));
                    const st = switch (aidx.get(self.zoir)) {
                        .struct_literal => |s| s,
                        else => return self.failAt(aidx, "add-on link must be a struct", .{}),
                    };
                    var link = model.AddonLink{ .name = "" };
                    for (st.names, 0..) |nm, j| {
                        const fnm = nm.get(self.zoir);
                        const fv = st.vals.at(@intCast(j));
                        if (std.mem.eql(u8, fnm, "name") or std.mem.eql(u8, fnm, "id")) {
                            link.name = try self.arena.dupe(u8, try self.asEnumName(fv));
                        } else if (std.mem.eql(u8, fnm, "label")) {
                            link.label = try self.asString(fv);
                        } else if (std.mem.eql(u8, fnm, "scene") or std.mem.eql(u8, fnm, "load")) {
                            link.scene = try self.asString(fv);
                        } else if (std.mem.eql(u8, fnm, "pos") or std.mem.eql(u8, fnm, "mount")) {
                            link.pos = try self.asVec3Const(fv);
                        } else if (std.mem.eql(u8, fnm, "rot")) {
                            link.rot = try self.asVec3Const(fv);
                        } else if (std.mem.eql(u8, fnm, "resident")) {
                            link.resident = try self.asBool(fv);
                        } else if (std.mem.eql(u8, fnm, "auto")) {
                            link.auto = try self.asBool(fv);
                        } else if (std.mem.eql(u8, fnm, "closed_var") or std.mem.eql(u8, fnm, "gate_var")) {
                            link.closed_var = try self.arena.dupe(u8, try self.asEnumName(fv));
                        } else if (std.mem.eql(u8, fnm, "min_load") or std.mem.eql(u8, fnm, "min_load_sec") or std.mem.eql(u8, fnm, "travel")) {
                            link.min_load_sec = @max(try self.asFloat(fv), 0.0);
                        } else if (std.mem.eql(u8, fnm, "approach") or std.mem.eql(u8, fnm, "approach_bounds")) {
                            const br = switch (fv.get(self.zoir)) {
                                .array_literal => |ar| ar,
                                else => return self.failAt(fv, ".approach must be a 4-element tuple .{{ min_x, max_x, min_z, max_z }}", .{}),
                            };
                            if (br.len != 4) return self.failAt(fv, ".approach must have 4 numbers .{{ min_x, max_x, min_z, max_z }}", .{});
                            link.has_approach = true;
                            link.approach = .{
                                .min_x = try self.asFloat(br.at(0)),
                                .max_x = try self.asFloat(br.at(1)),
                                .min_z = try self.asFloat(br.at(2)),
                                .max_z = try self.asFloat(br.at(3)),
                            };
                        } else {
                            return self.failAt(fv, "unknown add-on link field '.{s}'", .{fnm});
                        }
                    }
                    if (link.name.len == 0) return self.failAt(aidx, "add-on link needs a .name", .{});
                    if (link.scene.len == 0 and !link.resident) {
                        return self.failAt(aidx, "add-on link '{s}' needs a .scene (or .resident = true)", .{link.name});
                    }
                    list[i] = link;
                }
                return list;
            },
            else => return self.failAt(idx, ".addons must be a tuple of add-on link structs", .{}),
        }
    }

    fn parseRemotes(self: *Walker, idx: Zoir.Node.Index) WalkError![]const model.RemoteDef {
        switch (idx.get(self.zoir)) {
            .empty_literal => return &.{},
            .array_literal => |range| {
                const list = try self.arena.alloc(model.RemoteDef, range.len);
                for (0..range.len) |i| {
                    const aidx = range.at(@intCast(i));
                    const st = switch (aidx.get(self.zoir)) {
                        .struct_literal => |s| s,
                        else => return self.failAt(aidx, "remote must be a struct", .{}),
                    };
                    var rem = model.RemoteDef{ .name = "" };
                    for (st.names, 0..) |nm, j| {
                        const fnm = nm.get(self.zoir);
                        const fv = st.vals.at(@intCast(j));
                        if (std.mem.eql(u8, fnm, "name") or std.mem.eql(u8, fnm, "id")) {
                            rem.name = try self.arena.dupe(u8, try self.asEnumName(fv));
                        } else if (std.mem.eql(u8, fnm, "label")) {
                            rem.label = try self.asString(fv);
                        } else if (std.mem.eql(u8, fnm, "scene") or std.mem.eql(u8, fnm, "load")) {
                            rem.scene = try self.asString(fv);
                        } else if (std.mem.eql(u8, fnm, "pos") or std.mem.eql(u8, fnm, "mount")) {
                            rem.pos = try self.asVec3Const(fv);
                        } else if (std.mem.eql(u8, fnm, "rot")) {
                            rem.rot = try self.asVec3Const(fv);
                        } else if (std.mem.eql(u8, fnm, "anchor")) {
                            const an = try self.asEnumName(fv);
                            if (std.mem.eql(u8, an, "fixed")) {
                                rem.anchor = .fixed;
                            } else if (std.mem.eql(u8, an, "planet") or std.mem.eql(u8, an, "orbit")) {
                                rem.anchor = .planet;
                            } else return self.failAt(fv, "unknown remote anchor '.{s}'", .{an});
                        } else if (std.mem.eql(u8, fnm, "orbit_period_h") or std.mem.eql(u8, fnm, "period_h")) {
                            rem.orbit_period_h = @max(try self.asFloat(fv), 0.01);
                        } else if (std.mem.eql(u8, fnm, "orbit_radius_scale") or std.mem.eql(u8, fnm, "radius_scale")) {
                            rem.orbit_radius_scale = try self.asFloat(fv);
                        } else if (std.mem.eql(u8, fnm, "orbit_elevation") or std.mem.eql(u8, fnm, "elevation")) {
                            rem.orbit_elevation = try self.asFloat(fv);
                        } else if (std.mem.eql(u8, fnm, "auto")) {
                            rem.auto = try self.asBool(fv);
                        } else if (std.mem.eql(u8, fnm, "min_load") or std.mem.eql(u8, fnm, "min_load_sec")) {
                            rem.min_load_sec = @max(try self.asFloat(fv), 0.0);
                        } else {
                            return self.failAt(fv, "unknown remote field '.{s}'", .{fnm});
                        }
                    }
                    if (rem.name.len == 0) return self.failAt(aidx, "remote needs a .name", .{});
                    if (rem.scene.len == 0) return self.failAt(aidx, "remote '{s}' needs a .scene", .{rem.name});
                    list[i] = rem;
                }
                return list;
            },
            else => return self.failAt(idx, ".remotes must be a tuple of remote structs", .{}),
        }
    }

    fn parseTileGrid(self: *Walker, idx: Zoir.Node.Index) WalkError!model.TileGridDef {
        const st = switch (idx.get(self.zoir)) {
            .struct_literal => |s| s,
            else => return self.failAt(idx, ".tile_grid must be a struct", .{}),
        };
        var grid = model.TileGridDef{};
        var has_asym = false;
        for (st.names, 0..) |nm, i| {
            const fnm = nm.get(self.zoir);
            const fv = st.vals.at(@intCast(i));
            if (std.mem.eql(u8, fnm, "prefix") or std.mem.eql(u8, fnm, "name")) {
                grid.prefix = try self.asString(fv);
            } else if (std.mem.eql(u8, fnm, "tile_size") or std.mem.eql(u8, fnm, "size")) {
                grid.tile_size = @max(try self.asFloat(fv), 1.0);
            } else if (std.mem.eql(u8, fnm, "max_abs") or std.mem.eql(u8, fnm, "extent")) {
                grid.max_abs = @intFromFloat(@max(try self.asFloat(fv), 0.0));
                if (!has_asym) {
                    grid.min_x = -grid.max_abs;
                    grid.max_x = grid.max_abs;
                    grid.min_y = -grid.max_abs;
                    grid.max_y = grid.max_abs;
                }
            } else if (std.mem.eql(u8, fnm, "min_x")) {
                has_asym = true;
                grid.min_x = @intFromFloat(try self.asFloat(fv));
            } else if (std.mem.eql(u8, fnm, "max_x")) {
                has_asym = true;
                grid.max_x = @intFromFloat(try self.asFloat(fv));
            } else if (std.mem.eql(u8, fnm, "min_y") or std.mem.eql(u8, fnm, "min_z")) {
                has_asym = true;
                grid.min_y = @intFromFloat(try self.asFloat(fv));
            } else if (std.mem.eql(u8, fnm, "max_y") or std.mem.eql(u8, fnm, "max_z")) {
                has_asym = true;
                grid.max_y = @intFromFloat(try self.asFloat(fv));
            } else {
                return self.failAt(fv, "unknown tile_grid field '.{s}'", .{fnm});
            }
        }
        if (has_asym) {
            const mx = @max(@abs(grid.min_x), @abs(grid.max_x));
            const my = @max(@abs(grid.min_y), @abs(grid.max_y));
            grid.max_abs = @intCast(@max(mx, my));
        }
        if (grid.prefix.len == 0) return self.failAt(idx, ".tile_grid needs a .prefix", .{});
        return grid;
    }

    fn parseMirror(self: *Walker, idx: Zoir.Node.Index) WalkError!model.MirrorDef {
        const st = switch (idx.get(self.zoir)) {
            .struct_literal => |s| s,
            else => return self.failAt(idx, ".mirror must be a struct", .{}),
        };
        var mirror = model.MirrorDef{};
        for (st.names, 0..) |nm, i| {
            const fnm = nm.get(self.zoir);
            const fv = st.vals.at(@intCast(i));
            if (std.mem.eql(u8, fnm, "pos") or std.mem.eql(u8, fnm, "position")) {
                mirror.pos = try self.asVec3Const(fv);
            } else if (std.mem.eql(u8, fnm, "normal")) {
                mirror.normal = (try self.asVec3Const(fv)).normalize();
            } else {
                return self.failAt(fv, "unknown mirror field '.{s}'", .{fnm});
            }
        }
        if (mirror.normal.lenSq() < 0.99) return self.failAt(idx, "mirror normal must not be zero", .{});
        return mirror;
    }

    fn parseComputerActions(self: *Walker, idx: Zoir.Node.Index) WalkError![]const model.ComputerAction {
        switch (idx.get(self.zoir)) {
            .empty_literal => return &.{},
            .array_literal => |range| {
                const list = try self.arena.alloc(model.ComputerAction, range.len);
                for (0..range.len) |i| {
                    const aidx = range.at(@intCast(i));
                    const st = switch (aidx.get(self.zoir)) {
                        .struct_literal => |s| s,
                        else => return self.failAt(aidx, "computer action must be a struct", .{}),
                    };
                    var act = model.ComputerAction{};
                    for (st.names, 0..) |nm, j| {
                        const fnm = nm.get(self.zoir);
                        const fv = st.vals.at(@intCast(j));
                        if (std.mem.eql(u8, fnm, "label") or std.mem.eql(u8, fnm, "title")) {
                            act.label = try self.asString(fv);
                        } else if (std.mem.eql(u8, fnm, "desc") or std.mem.eql(u8, fnm, "instructions") or std.mem.eql(u8, fnm, "help")) {
                            act.desc = try self.asString(fv);
                        } else if (std.mem.eql(u8, fnm, "requires") or std.mem.eql(u8, fnm, "when")) {
                            act.requires = try self.arena.dupe(u8, try self.asEnumName(fv));
                        } else if (std.mem.eql(u8, fnm, "blocked_msg") or std.mem.eql(u8, fnm, "locked_hint")) {
                            act.blocked_msg = try self.asString(fv);
                        } else if (std.mem.eql(u8, fnm, "look_at_control") or std.mem.eql(u8, fnm, "locate")) {
                            act.look_at_control = try self.arena.dupe(u8, try self.asEnumName(fv));
                        } else if (std.mem.eql(u8, fnm, "set_var") or std.mem.eql(u8, fnm, "set")) {
                            act.set_var = try self.arena.dupe(u8, try self.asEnumName(fv));
                        } else if (std.mem.eql(u8, fnm, "set_value") or std.mem.eql(u8, fnm, "value")) {
                            act.set_value = try self.asFloat(fv);
                        } else if (std.mem.eql(u8, fnm, "toggle_var") or std.mem.eql(u8, fnm, "toggle")) {
                            act.toggle_var = try self.arena.dupe(u8, try self.asEnumName(fv));
                        } else if (std.mem.eql(u8, fnm, "done_label")) {
                            act.done_label = try self.asString(fv);
                        } else if (std.mem.eql(u8, fnm, "toast")) {
                            act.toast = try self.asString(fv);
                        } else if (std.mem.eql(u8, fnm, "close_on_exec") or std.mem.eql(u8, fnm, "close")) {
                            act.close_on_exec = try self.asBool(fv);
                        } else {
                            return self.failAt(fv, "unknown computer action field '.{s}'", .{fnm});
                        }
                    }
                    list[i] = act;
                }
                return list;
            },
            else => return self.failAt(idx, ".actions must be a tuple of action structs", .{}),
        }
    }

    fn parseSingleComputer(self: *Walker, default_name: []const u8, idx: Zoir.Node.Index) WalkError!model.ComputerDef {
        const st = switch (idx.get(self.zoir)) {
            .struct_literal => |s| s,
            else => return self.failAt(idx, "computer definition must be a struct", .{}),
        };
        var cp = model.ComputerDef{ .name = default_name };
        for (st.names, 0..) |nm, j| {
            const fnm = nm.get(self.zoir);
            const fv = st.vals.at(@intCast(j));
            if (std.mem.eql(u8, fnm, "name") or std.mem.eql(u8, fnm, "id")) {
                cp.name = try self.arena.dupe(u8, try self.asEnumName(fv));
            } else if (std.mem.eql(u8, fnm, "title")) {
                cp.title = try self.asString(fv);
            } else if (std.mem.eql(u8, fnm, "subtitle")) {
                cp.subtitle = try self.asString(fv);
            } else if (std.mem.eql(u8, fnm, "theme")) {
                cp.theme = try self.parseScreenTheme(fv);
            } else if (std.mem.eql(u8, fnm, "usage_guide") or std.mem.eql(u8, fnm, "instructions") or std.mem.eql(u8, fnm, "guide")) {
                cp.usage_guide = try self.asString(fv);
            } else if (std.mem.eql(u8, fnm, "lines")) {
                cp.lines = try self.parseStringLines(fv);
            } else if (std.mem.eql(u8, fnm, "states")) {
                cp.states = try self.parseScreenStates(fv);
            } else if (std.mem.eql(u8, fnm, "actions")) {
                cp.actions = try self.parseComputerActions(fv);
            } else {
                return self.failAt(fv, "unknown computer field '.{s}'", .{fnm});
            }
        }
        return cp;
    }

    fn parseComputers(self: *Walker, idx: Zoir.Node.Index) WalkError![]const model.ComputerDef {
        switch (idx.get(self.zoir)) {
            .empty_literal => return &.{},
            .struct_literal => |st| {
                const list = try self.arena.alloc(model.ComputerDef, st.names.len);
                for (st.names, 0..) |nm, i| {
                    const comp_name = try self.arena.dupe(u8, nm.get(self.zoir));
                    list[i] = try self.parseSingleComputer(comp_name, st.vals.at(@intCast(i)));
                }
                return list;
            },
            .array_literal => |range| {
                const list = try self.arena.alloc(model.ComputerDef, range.len);
                for (0..range.len) |i| {
                    list[i] = try self.parseSingleComputer("terminal", range.at(@intCast(i)));
                }
                return list;
            },
            else => return self.failAt(idx, ".computers must be a struct or tuple of computer definitions", .{}),
        }
    }

    fn parseProtocol(self: *Walker, idx: Zoir.Node.Index) WalkError!model.ProtocolSpec {
        const st = switch (idx.get(self.zoir)) {
            .struct_literal => |s| s,
            else => return self.failAt(idx, ".protocol must be a struct", .{}),
        };
        var pr = model.ProtocolSpec{};
        for (st.names, 0..) |nm, i| {
            const fnm = nm.get(self.zoir);
            const fv = st.vals.at(@intCast(i));
            if (std.mem.eql(u8, fnm, "title")) {
                pr.title = try self.asString(fv);
            } else if (std.mem.eql(u8, fnm, "summary") or std.mem.eql(u8, fnm, "subtitle")) {
                pr.summary = try self.asString(fv);
            } else if (std.mem.eql(u8, fnm, "done_summary")) {
                pr.done_summary = try self.asString(fv);
            } else if (std.mem.eql(u8, fnm, "done_target_control") or std.mem.eql(u8, fnm, "done_control")) {
                pr.done_target_control = try self.arena.dupe(u8, try self.asEnumName(fv));
            } else if (std.mem.eql(u8, fnm, "steps")) {
                const sr = switch (fv.get(self.zoir)) {
                    .array_literal => |ar| ar,
                    .empty_literal => continue,
                    else => return self.failAt(fv, ".steps must be a tuple of protocol steps", .{}),
                };
                const steps = try self.arena.alloc(model.ProtocolStep, sr.len);
                for (0..sr.len) |si| {
                    const sidx = sr.at(@intCast(si));
                    const sst = switch (sidx.get(self.zoir)) {
                        .struct_literal => |s| s,
                        else => return self.failAt(sidx, "protocol step must be a struct", .{}),
                    };
                    var step = model.ProtocolStep{};
                    for (sst.names, 0..) |snm, sj| {
                        const sfn = snm.get(self.zoir);
                        const sfv = sst.vals.at(@intCast(sj));
                        if (std.mem.eql(u8, sfn, "title") or std.mem.eql(u8, sfn, "label")) {
                            step.title = try self.asString(sfv);
                        } else if (std.mem.eql(u8, sfn, "instruction") or std.mem.eql(u8, sfn, "guide")) {
                            step.instruction = try self.asString(sfv);
                        } else if (std.mem.eql(u8, sfn, "done_when") or std.mem.eql(u8, sfn, "when")) {
                            step.done_when = try self.arena.dupe(u8, try self.asEnumName(sfv));
                        } else if (std.mem.eql(u8, sfn, "target_control") or std.mem.eql(u8, sfn, "control")) {
                            step.target_control = try self.arena.dupe(u8, try self.asEnumName(sfv));
                        } else {
                            return self.failAt(sfv, "unknown protocol step field '.{s}'", .{sfn});
                        }
                    }
                    steps[si] = step;
                }
                pr.steps = steps;
            } else {
                return self.failAt(fv, "unknown protocol field '.{s}'", .{fnm});
            }
        }
        return pr;
    }

    fn parseGlances(self: *Walker, idx: Zoir.Node.Index) WalkError![]const model.GlanceDef {
        switch (idx.get(self.zoir)) {
            .empty_literal => return &.{},
            .array_literal => |range| {
                const list = try self.arena.alloc(model.GlanceDef, range.len);
                for (0..range.len) |i| {
                    const gidx = range.at(@intCast(i));
                    const st = switch (gidx.get(self.zoir)) {
                        .struct_literal => |s| s,
                        else => return self.failAt(gidx, "glance must be a struct", .{}),
                    };
                    var g = model.GlanceDef{ .name = "View", .yaw_deg = 0, .pitch_deg = -8 };
                    for (st.names, 0..) |nm, j| {
                        const fnm = nm.get(self.zoir);
                        const fv = st.vals.at(@intCast(j));
                        if (std.mem.eql(u8, fnm, "name")) g.name = try self.asString(fv) else if (std.mem.eql(u8, fnm, "yaw")) g.yaw_deg = try self.asFloat(fv) else if (std.mem.eql(u8, fnm, "pitch")) g.pitch_deg = try self.asFloat(fv) else if (std.mem.eql(u8, fnm, "lean")) g.lean = try self.asFloat(fv) else return self.failAt(fv, "unknown glance field '.{s}'", .{fnm});
                    }
                    list[i] = g;
                }
                return list;
            },
            else => return self.failAt(idx, ".glances must be a tuple", .{}),
        }
    }

    fn parseEnvironment(self: *Walker, idx: Zoir.Node.Index) WalkError!model.Environment {
        const st = switch (idx.get(self.zoir)) {
            .struct_literal => |s| s,
            .empty_literal => return .{},
            else => return self.failAt(idx, ".environment must be a struct", .{}),
        };
        var env = model.Environment{};
        for (st.names, 0..) |nm, i| {
            const fnm = nm.get(self.zoir);
            const fv = st.vals.at(@intCast(i));
            if (std.mem.eql(u8, fnm, "sky_top")) env.sky_top = try self.asVec3Const(fv) else if (std.mem.eql(u8, fnm, "sky_horizon")) env.sky_horizon = try self.asVec3Const(fv) else if (std.mem.eql(u8, fnm, "sky_bottom")) env.sky_bottom = try self.asVec3Const(fv) else if (std.mem.eql(u8, fnm, "nebula_color")) env.nebula_color = try self.asVec3Const(fv) else if (std.mem.eql(u8, fnm, "nebula_accent")) env.nebula_accent = try self.asVec3Const(fv) else if (std.mem.eql(u8, fnm, "planet_dir")) env.planet_dir = (try self.asVec3Const(fv)).normalize() else if (std.mem.eql(u8, fnm, "planet_color")) env.planet_color = try self.asVec3Const(fv) else if (std.mem.eql(u8, fnm, "planet_radius")) env.planet_radius = try self.asFloat(fv) else if (std.mem.eql(u8, fnm, "planet_center")) env.planet_center = try self.asVec3Const(fv) else if (std.mem.eql(u8, fnm, "planet_radius_world")) env.planet_radius_world = try self.asFloat(fv) else if (std.mem.eql(u8, fnm, "star_density")) env.star_density = try self.asFloat(fv) else if (std.mem.eql(u8, fnm, "sun_dir")) env.sun_dir = try self.parseVec3Val(fv) else if (std.mem.eql(u8, fnm, "sun_color")) env.sun_color = try self.asVec3Const(fv) else if (std.mem.eql(u8, fnm, "sun_intensity")) env.sun_intensity = try self.parseScalarVal(fv) else if (std.mem.eql(u8, fnm, "hemi_sky")) env.hemi_sky = try self.asVec3Const(fv) else if (std.mem.eql(u8, fnm, "hemi_ground")) env.hemi_ground = try self.asVec3Const(fv) else if (std.mem.eql(u8, fnm, "ambient")) env.ambient = try self.parseScalarVal(fv) else if (std.mem.eql(u8, fnm, "fog_color")) env.fog_color = try self.asVec3Const(fv) else if (std.mem.eql(u8, fnm, "fog_density")) env.fog_density = try self.asFloat(fv) else return self.failAt(fv, "unknown environment field '.{s}'", .{fnm});
        }
        return env;
    }

    fn parseVars(self: *Walker, idx: Zoir.Node.Index) WalkError![]const model.VarDef {
        switch (idx.get(self.zoir)) {
            .empty_literal => return &.{},
            .struct_literal => |st| {
                const vars = try self.arena.alloc(model.VarDef, st.names.len);
                for (st.names, 0..) |nm, i| {
                    vars[i] = .{
                        .name = try self.arena.dupe(u8, nm.get(self.zoir)),
                        .val = try self.parseScalarVal(st.vals.at(@intCast(i))),
                    };
                }
                return vars;
            },
            else => return self.failAt(idx, ".vars must be a struct", .{}),
        }
    }

    fn parseSims(self: *Walker, idx: Zoir.Node.Index) WalkError![]const model.SimVar {
        switch (idx.get(self.zoir)) {
            .empty_literal => return &.{},
            .array_literal => |arr| {
                const sims = try self.arena.alloc(model.SimVar, arr.len);
                for (0..arr.len) |i| {
                    const st = switch (arr.at(@intCast(i)).get(self.zoir)) {
                        .struct_literal => |s| s,
                        else => return self.failAt(arr.at(@intCast(i)), ".sims entries must be structs", .{}),
                    };
                    var sim = model.SimVar{};
                    for (st.names, 0..) |nm, j| {
                        const fnm = nm.get(self.zoir);
                        const fv = st.vals.at(@intCast(j));
                        if (std.mem.eql(u8, fnm, "name")) {
                            sim.name = try self.asString(fv);
                        } else if (std.mem.eql(u8, fnm, "active_when") or std.mem.eql(u8, fnm, "when")) {
                            sim.active_when = try self.asString(fv);
                        } else if (std.mem.eql(u8, fnm, "rate") or std.mem.eql(u8, fnm, "fill")) {
                            sim.rate = try self.asFloat(fv);
                        } else if (std.mem.eql(u8, fnm, "decay") or std.mem.eql(u8, fnm, "drain")) {
                            sim.decay = try self.asFloat(fv);
                        } else if (std.mem.eql(u8, fnm, "min")) {
                            sim.min = try self.asFloat(fv);
                        } else if (std.mem.eql(u8, fnm, "max")) {
                            sim.max = try self.asFloat(fv);
                        } else if (std.mem.eql(u8, fnm, "initial") or std.mem.eql(u8, fnm, "start")) {
                            sim.initial = try self.asFloat(fv);
                        } else {
                            return self.failAt(fv, "unknown sim field '.{s}'", .{fnm});
                        }
                    }
                    if (sim.name.len == 0) return self.failAt(arr.at(@intCast(i)), "sim needs a '.name'", .{});
                    sim.initial = m.clamp(sim.initial, sim.min, sim.max);
                    sims[i] = sim;
                }
                return sims;
            },
            else => return self.failAt(idx, ".sims must be an array of structs", .{}),
        }
    }

    fn walkRoot(self: *Walker, out_scene: *model.Scene) WalkError!void {
        const root = Zoir.Node.Index.root;
        const st = switch (root.get(self.zoir)) {
            .struct_literal => |s| s,
            else => return self.failAt(root, "workspace root must be a ZON struct .{{ ... }}", .{}),
        };

        // Pass 1: parse materials first so prefabs & nodes can reference material names in any order
        try self.materials.append(self.arena, .{ .name = "default" });
        for (st.names, 0..) |nm, i| {
            if (std.mem.eql(u8, nm.get(self.zoir), "materials")) {
                self.materials.clearRetainingCapacity();
                try self.parseMaterials(st.vals.at(@intCast(i)));
                if (self.materials.items.len == 0) {
                    try self.materials.append(self.arena, .{ .name = "default" });
                }
            }
        }
        out_scene.materials = self.materials.items;

        // Pass 2: parse prefabs & camera before nodes and spawns
        for (st.names, 0..) |nm, i| {
            const fnm = nm.get(self.zoir);
            if (std.mem.eql(u8, fnm, "prefabs")) {
                out_scene.prefabs = try self.parsePrefabs(st.vals.at(@intCast(i)));
            } else if (std.mem.eql(u8, fnm, "camera")) {
                out_scene.camera = try self.parseCamera(st.vals.at(@intCast(i)));
            }
        }

        // Pass 3: parse all remaining root sections
        for (st.names, 0..) |nm, i| {
            const fnm = nm.get(self.zoir);
            const fv = st.vals.at(@intCast(i));
            if (std.mem.eql(u8, fnm, "space") or std.mem.eql(u8, fnm, "deepfield") or std.mem.eql(u8, fnm, "workspace")) {
                _ = try self.asFloat(fv);
            } else if (std.mem.eql(u8, fnm, "name")) {
                out_scene.name = try self.asString(fv);
            } else if (std.mem.eql(u8, fnm, "description")) {
                out_scene.description = try self.asString(fv);
            } else if (std.mem.eql(u8, fnm, "time")) {
                const tst = switch (fv.get(self.zoir)) {
                    .struct_literal => |s| s,
                    else => return self.failAt(fv, ".time must be a struct", .{}),
                };
                for (tst.names, 0..) |tnm, j| {
                    const tfn = tnm.get(self.zoir);
                    const tv = tst.vals.at(@intCast(j));
                    if (std.mem.eql(u8, tfn, "duration")) {
                        out_scene.duration = @max(try self.asFloat(tv), 0.1);
                    } else if (std.mem.eql(u8, tfn, "loop")) {
                        out_scene.loop = try self.asBool(tv);
                    } else return self.failAt(tv, "unknown time field '.{s}'", .{tfn});
                }
            } else if (std.mem.eql(u8, fnm, "spawns")) {
                out_scene.spawns = try self.parseSpawns(fv, out_scene.camera);
            } else if (std.mem.eql(u8, fnm, "controls") or std.mem.eql(u8, fnm, "portals")) {
                out_scene.controls = try self.parseControls(fv);
            } else if (std.mem.eql(u8, fnm, "computers") or std.mem.eql(u8, fnm, "terminals")) {
                out_scene.computers = try self.parseComputers(fv);
            } else if (std.mem.eql(u8, fnm, "protocol")) {
                out_scene.protocol = try self.parseProtocol(fv);
            } else if (std.mem.eql(u8, fnm, "walkable")) {
                out_scene.walkable = try self.parseWalkable(fv);
            } else if (std.mem.eql(u8, fnm, "addons") or std.mem.eql(u8, fnm, "links")) {
                out_scene.addons = try self.parseAddons(fv);
            } else if (std.mem.eql(u8, fnm, "remotes")) {
                out_scene.remotes = try self.parseRemotes(fv);
            } else if (std.mem.eql(u8, fnm, "tile_grid") or std.mem.eql(u8, fnm, "tiles")) {
                out_scene.tile_grid = try self.parseTileGrid(fv);
            } else if (std.mem.eql(u8, fnm, "mirror")) {
                out_scene.mirror = try self.parseMirror(fv);
            } else if (std.mem.eql(u8, fnm, "glances")) {
                out_scene.glances = try self.parseGlances(fv);
            } else if (std.mem.eql(u8, fnm, "vars")) {
                out_scene.vars = try self.parseVars(fv);
            } else if (std.mem.eql(u8, fnm, "sims") or std.mem.eql(u8, fnm, "pumps")) {
                out_scene.sims = try self.parseSims(fv);
            } else if (std.mem.eql(u8, fnm, "environment")) {
                out_scene.environment = try self.parseEnvironment(fv);
            } else if (std.mem.eql(u8, fnm, "materials") or std.mem.eql(u8, fnm, "prefabs") or std.mem.eql(u8, fnm, "camera")) {
                // Already parsed
            } else if (std.mem.eql(u8, fnm, "lights")) {
                out_scene.lights = try self.parseLights(fv);
            } else if (std.mem.eql(u8, fnm, "nodes") or std.mem.eql(u8, fnm, "objects") or std.mem.eql(u8, fnm, "fields")) {
                out_scene.nodes = try self.parseNodeList(fv);
            } else {
                return self.failAt(fv, "unknown top-level workspace field '.{s}'", .{fnm});
            }
        }
    }
};

pub fn parseScene(gpa: Allocator, source: [:0]const u8, file_label: []const u8) Allocator.Error!ParseResult {
    var ast = try Ast.parse(gpa, source, .{ .mode = .zon });
    defer ast.deinit(gpa);

    if (ast.errors.len > 0) {
        const err = ast.errors[0];
        const loc = ast.tokenLocation(0, err.token);
        var aw: std.Io.Writer.Allocating = .init(gpa);
        defer aw.deinit();
        aw.writer.print("{s}:{d}:{d}: syntax error: ", .{ file_label, loc.line + 1, loc.column + 1 }) catch return error.OutOfMemory;
        ast.renderError(err, &aw.writer) catch return error.OutOfMemory;
        const owned = try aw.toOwnedSlice();
        return .{ .err = .{
            .diag = .{ .line = loc.line + 1, .col = loc.column + 1, .message = owned },
            .owned_msg = owned,
            .gpa = gpa,
        } };
    }

    var zoir = try ZonGen.generate(gpa, ast, .{ .parse_str_lits = true });
    defer zoir.deinit(gpa);

    if (zoir.hasCompileErrors()) {
        const cerr = zoir.compile_errors[0];
        const tok: Ast.TokenIndex = cerr.token.unwrap() orelse 0;
        const loc = ast.tokenLocation(0, tok);
        const owned = try std.fmt.allocPrint(gpa, "{s}:{d}:{d}: ZON error: {s}", .{
            file_label,
            loc.line + 1,
            loc.column + 1,
            cerr.msg.get(&zoir),
        });
        return .{ .err = .{
            .diag = .{ .line = loc.line + 1, .col = loc.column + 1, .message = owned },
            .owned_msg = owned,
            .gpa = gpa,
        } };
    }

    var scene = model.Scene{
        .arena = std.heap.ArenaAllocator.init(gpa),
    };
    errdefer scene.deinit();

    var walker = Walker{
        .gpa = gpa,
        .arena = scene.arena.allocator(),
        .ast = &ast,
        .zoir = &zoir,
        .file_label = file_label,
    };

    walker.walkRoot(&scene) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.SemanticError => {
            scene.deinit();
            return .{ .err = .{
                .diag = .{ .line = walker.diag_line, .col = walker.diag_col, .message = walker.diag_msg },
                .owned_msg = walker.diag_msg,
                .gpa = gpa,
            } };
        },
    };

    // A summon pad for a link with a closed_var also acts as that door's open/close control
    // once the linked scene is ready.
    for (@constCast(scene.controls)) |*ctrl| {
        if (ctrl.kind != .summon or ctrl.toggle_var.len > 0) continue;
        if (scene.findAddon(ctrl.addon)) |link| {
            if (link.closed_var.len > 0) {
                ctrl.toggle_var = link.closed_var;
                ctrl.runtime = true;
            }
        }
    }

    return .{ .ok = scene };
}

test "parse workspace scene with prefabs, repeats, screens, and lights" {
    const src: [:0]const u8 =
        \\.{
        \\    .space = 1,
        \\    .name = "Test Desk",
        \\    .camera = .{ .mode = .seated, .seat_eye = .{ 0, 1.2, 1.1 } },
        \\    .materials = .{
        \\        .walnut = .{ .albedo = .{ 0.4, 0.25, 0.15 }, .pattern = .wood },
        \\    },
        \\    .prefabs = .{
        \\        .keycap = .{ .shape = .{ .bevel_box = .{ .dim = .{ 0.016, 0.010, 0.016 }, .bevel = 0.002 } } },
        \\    },
        \\    .lights = .{
        \\        .{ .name = "lamp", .pos = .{ -0.6, 1.2, -0.2 }, .intensity = 2.0 },
        \\    },
        \\    .spawns = .{
        \\        .from_hall = .{ .mode = .walk, .pos = .{ 0, 1.5, 2.0 }, .yaw = 180.0, .bounds = .{ -1.0, 1.0, -5.0, 5.0 } },
        \\    },
        \\    .controls = .{
        \\        .{ .name = "door_ctrl", .label = "Hallway", .prompt = "Enter Hallway", .pos = .{ 0.4, 1.3, 2.5 }, .target_scene = "corridor.dfs", .target_spawn = .from_office },
        \\    },
        \\    .nodes = .{
        \\        .{ .name = "desk", .shape = .{ .bevel_box = .{ .dim = .{ 1.6, 0.04, 0.8 }, .bevel = 0.005 } }, .material = .walnut },
        \\        .{ .use = .keycap, .repeat = .{ .count = 4, .step = .{ 0.02, 0, 0 } } },
        \\        .{ .name = "crt", .screen = .{ .size = .{ 0.4, 0.25 }, .theme = .amber, .title = "SYS", .lines = .{ "READY >" } } },
        \\    },
        \\}
    ;
    var res = try parseScene(std.testing.allocator, src, "test.dfs");
    switch (res) {
        .ok => |*sc| {
            defer sc.deinit();
            try std.testing.expectEqualStrings("Test Desk", sc.name);
            try std.testing.expectEqual(@as(usize, 1), sc.prefabs.len);
            try std.testing.expectEqual(@as(usize, 3), sc.nodes.len);
            try std.testing.expectEqual(@as(usize, 1), sc.spawns.len);
            try std.testing.expectEqual(@as(usize, 1), sc.controls.len);
            try std.testing.expectEqualStrings("corridor.dfs", sc.controls[0].target_scene);
            try std.testing.expect(sc.findSpawn("from_hall") != null);
        },
        .err => |*e| {
            defer e.deinit();
            return error.TestUnexpectedResult;
        },
    }
}

test "parse planar mirror plane and mirror material" {
    const src: [:0]const u8 =
        \\.{
        \\    .name = "Mirror Test",
        \\    .mirror = .{ .pos = .{ -1.14, 1.58, -5.05 }, .normal = .{ 1, 0, 0 } },
        \\    .materials = .{ .silver = .{ .pattern = .mirror } },
        \\}
    ;
    var res = try parseScene(std.testing.allocator, src, "mirror_test.dfs");
    switch (res) {
        .ok => |*sc| {
            defer sc.deinit();
            try std.testing.expect(sc.mirror != null);
            try std.testing.expectApproxEqAbs(@as(f32, -1.14), sc.mirror.?.pos.x, 0.0001);
            try std.testing.expectApproxEqAbs(@as(f32, 1.0), sc.mirror.?.normal.x, 0.0001);
            try std.testing.expectEqual(model.PatternKind.mirror, sc.materials[0].pattern);
        },
        .err => |*e| {
            defer e.deinit();
            return error.TestUnexpectedResult;
        },
    }
}

test "parse interactive computers, protocol steps, gated controls, and screen states" {
    const src: [:0]const u8 =
        \\.{
        \\    .space = 1,
        \\    .name = "Protocol Bulkhead",
        \\    .protocol = .{
        \\        .title = "UNSEAL // SECTOR C",
        \\        .summary = "Equalize pressure and release locks.",
        \\        .done_summary = "Gate open.",
        \\        .done_target_control = .fwd_gate,
        \\        .steps = .{
        \\            .{ .title = "Equalize Pressure", .instruction = "Turn port valve.", .done_when = .eq_ok, .target_control = .valve_ctrl },
        \\        },
        \\    },
        \\    .computers = .{
        \\        .seal_term = .{
        \\            .title = "SEAL MATRIX",
        \\            .theme = .cyan,
        \\            .usage_guide = "Press [1] to unseal once equalized.",
        \\            .lines = .{ "GATE: LOCKED" },
        \\            .states = .{
        \\                .{ .when = "gate_open", .theme = .green, .lines = .{ "GATE: OPEN" } },
        \\            },
        \\            .actions = .{
        \\                .{ .label = "Release Locks", .requires = "eq_ok", .set_var = .gate_open, .close_on_exec = true },
        \\            },
        \\        },
        \\    },
        \\    .controls = .{
        \\        .{ .name = "fwd_gate", .label = "Bridge Spine", .requires = "gate_open", .locked_computer = .seal_term, .target_scene = "bridge_spine.dfs" },
        \\        .{ .name = "valve_ctrl", .label = "Atmos Valve", .set_var = .eq_ok, .instructions = "Turns N2/O2 wheel." },
        \\        .{ .name = "term_ctrl", .label = "Seal Computer", .computer = .seal_term },
        \\    },
        \\    .nodes = .{
        \\        .{
        \\            .name = "plaque",
        \\            .screen = .{
        \\                .size = .{ 0.8, 0.12 },
        \\                .theme = .plaque,
        \\                .mode = .label,
        \\                .title = "SEALED",
        \\                .states = .{ .{ .when = "gate_open", .title = "OPEN" } },
        \\            },
        \\        },
        \\    },
        \\}
    ;
    var res = try parseScene(std.testing.allocator, src, "proto_test.dfs");
    switch (res) {
        .ok => |*sc| {
            defer sc.deinit();
            try std.testing.expect(sc.protocol != null);
            try std.testing.expectEqual(@as(usize, 1), sc.protocol.?.steps.len);
            try std.testing.expectEqual(@as(usize, 1), sc.computers.len);
            try std.testing.expectEqual(@as(usize, 3), sc.controls.len);
            try std.testing.expectEqual(model.ControlKind.portal, sc.controls[0].kind);
            try std.testing.expectEqual(model.ControlKind.action, sc.controls[1].kind);
            try std.testing.expectEqual(model.ControlKind.computer, sc.controls[2].kind);
            try std.testing.expectEqual(@as(?usize, 0), sc.findComputerIdx("seal_term"));
            try std.testing.expectEqual(@as(usize, 1), sc.nodes[0].screen.?.states.len);
        },
        .err => |*e| {
            defer e.deinit();
            return error.TestUnexpectedResult;
        },
    }
}

test "parse add-on links and summon controls" {
    const src: [:0]const u8 =
        \\.{
        \\    .space = 1,
        \\    .name = "Linked Bulkhead",
        \\    .addons = .{
        \\        .{ .name = "lift", .label = "LIFT", .scene = "lift.dfs", .pos = .{ 3.2, 0, -2.1 }, .rot = .{ 0, -90, 0 }, .min_load = 1.5, .closed_var = .lift_closed, .approach = .{ 1.5, 3.6, -2.4, -1.8 } },
        \\        .{ .name = "deck_b", .resident = true },
        \\    },
        \\    .controls = .{
        \\        .{ .name = "call_lift", .addon = .lift, .label = "Lift", .done_badge = "OPEN" },
        \\        .{ .name = "plain", .label = "No link" },
        \\    },
        \\}
    ;
    var res = try parseScene(std.testing.allocator, src, "addons_test.dfs");
    switch (res) {
        .ok => |*sc| {
            defer sc.deinit();
            try std.testing.expectEqual(@as(usize, 2), sc.addons.len);
            const lift = sc.findAddon("lift").?;
            try std.testing.expectEqualStrings("lift.dfs", lift.scene);
            try std.testing.expectEqualStrings("LIFT", lift.label);
            try std.testing.expectApproxEqAbs(@as(f32, -90.0), lift.rot.y, 1e-5);
            try std.testing.expectApproxEqAbs(@as(f32, 1.5), lift.min_load_sec, 1e-5);
            try std.testing.expect(lift.has_approach);
            try std.testing.expectApproxEqAbs(@as(f32, 3.6), lift.approach.max_x, 1e-5);
            try std.testing.expect(!lift.resident);
            try std.testing.expect(sc.findAddon("deck_b").?.resident);
            try std.testing.expect(sc.findAddon("missing") == null);
            // `.addon = ...` on a control implies the summon kind
            try std.testing.expectEqual(model.ControlKind.summon, sc.controls[0].kind);
            try std.testing.expectEqualStrings("lift", sc.controls[0].addon);
            try std.testing.expectEqualStrings("lift_closed", sc.controls[0].toggle_var);
            try std.testing.expectEqualStrings("OPEN", sc.controls[0].done_badge);
            try std.testing.expectEqual(model.ControlKind.portal, sc.controls[1].kind);
        },
        .err => |*e| {
            defer e.deinit();
            std.debug.print("parse error: {s}\n", .{e.diag.message});
            return error.TestUnexpectedResult;
        },
    }
}

test "add-on links without a scene or resident flag are rejected" {
    const src: [:0]const u8 =
        \\.{
        \\    .space = 1,
        \\    .addons = .{ .{ .name = "lonely" } },
        \\}
    ;
    var res = try parseScene(std.testing.allocator, src, "bad_addon.dfs");
    switch (res) {
        .ok => |*sc| {
            sc.deinit();
            return error.TestUnexpectedResult;
        },
        .err => |*e| {
            defer e.deinit();
            try std.testing.expect(std.mem.indexOf(u8, e.diag.message, "lonely") != null);
        },
    }
}

test "parse nozzle_ring shape for hollow engine micro-nozzle rings" {
    const src: [:0]const u8 =
        \\.{
        \\    .space = 1,
        \\    .name = "Engine Test",
        \\    .materials = .{ .trim = .{ .albedo = .{ 0.5, 0.5, 0.5 } } },
        \\    .nodes = .{
        \\        .{ .shape = .{ .nozzle_ring = .{ .ring_r = 3.16, .count = 32, .r_bottom = 0.12, .r_top = 0.22, .h = 1.35, .cup_wall = 0.036, .cant_deg = -15.0, .sides = 8 } }, .material = .trim },
        \\    },
        \\}
    ;
    var res = try parseScene(std.testing.allocator, src, "engine_ring.dfs");
    switch (res) {
        .ok => |*sc| {
            defer sc.deinit();
            try std.testing.expectEqual(@as(usize, 1), sc.nodes.len);
            const nr = sc.nodes[0].shape.nozzle_ring;
            try std.testing.expectEqual(@as(u16, 32), nr.count);
            try std.testing.expectApproxEqAbs(@as(f32, 3.16), nr.ring_r, 1e-4);
            try std.testing.expectApproxEqAbs(@as(f32, -15.0), nr.cant_deg, 1e-4);
            try std.testing.expectApproxEqAbs(@as(f32, 0.036), nr.cup_wall, 1e-5);
        },
        .err => |*e| {
            defer e.deinit();
            std.debug.print("parse error: {s}\n", .{e.diag.message});
            return error.TestUnexpectedResult;
        },
    }
}

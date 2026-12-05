const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Ast = std.zig.Ast;
const Zoir = std.zig.Zoir;
const ZonGen = std.zig.ZonGen;
const StateStore = @import("scene/state.zig").StateStore;

pub const ENV_SAVE_FILE = "SPACE_SAVE_FILE";
pub const ENV_SAVE_ALIAS = "SPACE_SAVE";
pub const DEFAULT_REL_PATH = ".space/save.zon";

/// Resolve the game save file path:
/// - Checks `SPACE_SAVE_FILE` (or `SPACE_SAVE` fallback) when non-empty, expanding leading `~/`.
/// - Otherwise defaults to `~/.space/save.zon` (single save file per computer).
pub fn resolveSavePath(
    gpa: Allocator,
    env_override: ?[]const u8,
    home_dir: ?[]const u8,
) Allocator.Error![]u8 {
    const trimmed_home = if (home_dir) |h| std.mem.trim(u8, h, " \t\r\n") else "";

    if (env_override) |raw_ov| {
        const ov = std.mem.trim(u8, raw_ov, " \t\r\n");
        if (ov.len > 0) {
            if (std.mem.eql(u8, ov, "~") and trimmed_home.len > 0) {
                return gpa.dupe(u8, trimmed_home);
            }
            if (std.mem.startsWith(u8, ov, "~/") and trimmed_home.len > 0) {
                return std.fs.path.join(gpa, &.{ trimmed_home, ov[2..] });
            }
            return gpa.dupe(u8, ov);
        }
    }

    if (trimmed_home.len > 0) {
        return std.fs.path.join(gpa, &.{ trimmed_home, ".space", "save.zon" });
    }
    return gpa.dupe(u8, DEFAULT_REL_PATH);
}

pub fn resolveSavePathFromEnv(
    gpa: Allocator,
    environ_map: *const std.process.Environ.Map,
) Allocator.Error![]u8 {
    const ov = environ_map.get(ENV_SAVE_FILE) orelse environ_map.get(ENV_SAVE_ALIAS);
    const home = environ_map.get("HOME");
    return resolveSavePath(gpa, ov, home);
}

pub const ParseError = error{
    InvalidSaveSyntax,
    InvalidSaveFormat,
    OutOfMemory,
};

/// Serialize `StateStore` into deterministic, human-readable ZON (`save.zon`).
pub fn serializeStateAlloc(gpa: Allocator, state: *const StateStore) Allocator.Error![]u8 {
    const EntryRef = struct {
        name: []const u8,
        target: f32,
    };

    var count: usize = 0;
    const sorted = try gpa.alloc(EntryRef, state.entries.items.len);
    defer gpa.free(sorted);
    for (state.entries.items) |e| {
        if (e.ephemeral) continue;
        sorted[count] = .{ .name = e.name, .target = e.target };
        count += 1;
    }
    const entries = sorted[0..count];

    std.mem.sort(EntryRef, entries, {}, struct {
        fn lessThan(_: void, a: EntryRef, b: EntryRef) bool {
            return std.mem.order(u8, a.name, b.name) == .lt;
        }
    }.lessThan);

    var aw: Io.Writer.Allocating = .init(gpa);
    defer aw.deinit();

    aw.writer.writeAll(".{\n    .version = 1,\n") catch return error.OutOfMemory;
    if (entries.len == 0) {
        aw.writer.writeAll("    .states = .{},\n") catch return error.OutOfMemory;
    } else {
        aw.writer.writeAll("    .states = .{\n") catch return error.OutOfMemory;
        for (entries) |item| {
            if (@abs(item.target - 1.0) <= 1e-5) {
                aw.writer.print("        .{f} = true,\n", .{std.zig.fmtId(item.name)}) catch return error.OutOfMemory;
            } else if (@abs(item.target) <= 1e-5) {
                aw.writer.print("        .{f} = false,\n", .{std.zig.fmtId(item.name)}) catch return error.OutOfMemory;
            } else {
                aw.writer.print("        .{f} = {d:.4},\n", .{ std.zig.fmtId(item.name), item.target }) catch return error.OutOfMemory;
            }
        }
        aw.writer.writeAll("    },\n") catch return error.OutOfMemory;
    }
    aw.writer.writeAll("}\n") catch return error.OutOfMemory;

    return aw.toOwnedSlice();
}

/// Parse ZON save data into `state` with `instant = true` so saved states apply immediately on frame 0.
pub fn parseIntoState(gpa: Allocator, source: [:0]const u8, state: *StateStore) ParseError!void {
    var ast = try Ast.parse(gpa, source, .{ .mode = .zon });
    defer ast.deinit(gpa);
    if (ast.errors.len > 0) return error.InvalidSaveSyntax;

    var zoir = try ZonGen.generate(gpa, ast, .{ .parse_str_lits = true });
    defer zoir.deinit(gpa);
    if (zoir.hasCompileErrors()) return error.InvalidSaveSyntax;

    const root = Zoir.Node.Index.root;
    const st = switch (root.get(&zoir)) {
        .struct_literal => |s| s,
        .empty_literal => return,
        else => return error.InvalidSaveFormat,
    };

    const ParsedPair = struct { key: []const u8, val: f32 };
    var pairs: std.ArrayList(ParsedPair) = .empty;
    defer pairs.deinit(gpa);

    for (st.names, 0..) |nm, i| {
        const field_name = nm.get(&zoir);
        const val_idx = st.vals.at(@intCast(i));
        if (std.mem.eql(u8, field_name, "states")) {
            switch (val_idx.get(&zoir)) {
                .empty_literal => {},
                .struct_literal => |sst| {
                    for (sst.names, 0..) |snm, j| {
                        const skey = snm.get(&zoir);
                        const sval_idx = sst.vals.at(@intCast(j));
                        const fval: f32 = switch (sval_idx.get(&zoir)) {
                            .true => 1.0,
                            .false => 0.0,
                            .int_literal => |il| switch (il) {
                                .small => |v| @floatFromInt(v),
                                .big => |b| @floatCast(b.toFloat(f64, .nearest_even)[0]),
                            },
                            .float_literal => |f| @floatCast(f),
                            else => return error.InvalidSaveFormat,
                        };
                        try pairs.append(gpa, .{ .key = skey, .val = fval });
                    }
                },
                else => return error.InvalidSaveFormat,
            }
        }
    }

    for (pairs.items) |p| {
        try state.setEx(p.key, p.val, true);
    }
}

/// Load save file from `path` into `state`. Returns `false` cleanly if the save file does not exist yet.
pub fn loadStateFromDisk(gpa: Allocator, io: Io, path: []const u8, state: *StateStore) !bool {
    if (path.len == 0) return false;
    const src = Io.Dir.cwd().readFileAllocOptions(
        io,
        path,
        gpa,
        .limited(1024 * 1024),
        .of(u8),
        0,
    ) catch |err| switch (err) {
        error.FileNotFound => return false,
        else => return err,
    };
    defer gpa.free(src);

    try parseIntoState(gpa, src, state);
    return true;
}

/// Atomically persist `state` to `path`, creating parent directories (e.g. `~/.space`) if needed.
pub fn saveStateToDisk(gpa: Allocator, io: Io, path: []const u8, state: *const StateStore) !void {
    if (path.len == 0) return;
    const bytes = try serializeStateAlloc(gpa, state);
    defer gpa.free(bytes);

    var atomic_file = try Io.Dir.cwd().createFileAtomic(io, path, .{
        .make_path = true,
        .replace = true,
    });
    defer atomic_file.deinit(io);

    try atomic_file.file.writeStreamingAll(io, bytes);
    try atomic_file.replace(io);
}

test "resolveSavePath defaults to ~/.space/save.zon and honors SPACE_SAVE_FILE override" {
    const gpa = std.testing.allocator;

    const p_default = try resolveSavePath(gpa, null, "/home/astronaut");
    defer gpa.free(p_default);
    try std.testing.expectEqualStrings("/home/astronaut/.space/save.zon", p_default);

    const p_empty = try resolveSavePath(gpa, "   ", "/home/astronaut");
    defer gpa.free(p_empty);
    try std.testing.expectEqualStrings("/home/astronaut/.space/save.zon", p_empty);

    const p_custom = try resolveSavePath(gpa, "/tmp/custom_cabin.zon", "/home/astronaut");
    defer gpa.free(p_custom);
    try std.testing.expectEqualStrings("/tmp/custom_cabin.zon", p_custom);

    const p_tilde = try resolveSavePath(gpa, "~/.space/alt_save.zon", "/home/astronaut");
    defer gpa.free(p_tilde);
    try std.testing.expectEqualStrings("/home/astronaut/.space/alt_save.zon", p_tilde);
}

test "saveStateToDisk and loadStateFromDisk persist cabin lamp states atomically" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    var rand_bytes: [8]u8 = undefined;
    io.random(&rand_bytes);
    const tmp_dir = try std.fmt.allocPrint(gpa, "/tmp/space_save_test_{s}", .{
        std.fmt.hex(std.mem.readInt(u64, &rand_bytes, .little)),
    });
    defer gpa.free(tmp_dir);
    defer Io.Dir.cwd().deleteTree(io, tmp_dir) catch {};

    const save_path = try std.fs.path.join(gpa, &.{ tmp_dir, ".space", "save.zon" });
    defer gpa.free(save_path);

    var st1 = StateStore.init(gpa);
    defer st1.deinit();

    // Missing save file returns false without error
    try std.testing.expectEqual(false, try loadStateFromDisk(gpa, io, save_path, &st1));

    // Toggle desk lamp OFF (from default 1.0 -> 0.0) and keep floor lamp ON (1.0)
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), try st1.toggleWithDefault("cabin_desk_lamp", 1.0), 1e-5);
    try st1.seedDefault("cabin_floor_lamp", 1.0);
    try saveStateToDisk(gpa, io, save_path, &st1);

    // Reload into a fresh StateStore (simulating app relaunch)
    var st2 = StateStore.init(gpa);
    defer st2.deinit();
    try std.testing.expectEqual(true, try loadStateFromDisk(gpa, io, save_path, &st2));

    // Seed defaults after loading save: saved values must take precedence over scene defaults!
    try st2.seedDefault("cabin_desk_lamp", 1.0);
    try st2.seedDefault("cabin_floor_lamp", 1.0);

    try std.testing.expectApproxEqAbs(@as(f32, 0.0), st2.get("cabin_desk_lamp"), 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), st2.getSmooth("cabin_desk_lamp"), 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), st2.get("cabin_floor_lamp"), 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), st2.getSmooth("cabin_floor_lamp"), 1e-5);
}

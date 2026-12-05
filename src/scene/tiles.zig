//! 3×3 city tile streaming for Quincy's Trading Post.
//! Keeps the player tile plus one ring of neighbours loaded as add-on links.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const m = @import("../math.zig");
const model = @import("model.zig");
const state_mod = @import("state.zig");
const addon = @import("addon.zig");
pub const TileCoord = struct {
    x: i32,
    y: i32,

    pub fn eql(a: TileCoord, b: TileCoord) bool {
        return a.x == b.x and a.y == b.y;
    }
};

pub fn worldToTile(pos: m.Vec3, tile_size: f32) TileCoord {
    const s = @max(tile_size, 1.0);
    return .{
        .x = @intFromFloat(@floor(pos.x / s + 0.5)),
        .y = @intFromFloat(@floor(pos.z / s + 0.5)),
    };
}

pub fn tileOrigin(coord: TileCoord, tile_size: f32) m.Vec3 {
    const s = @max(tile_size, 1.0);
    return m.Vec3.init(@as(f32, @floatFromInt(coord.x)) * s, 0, @as(f32, @floatFromInt(coord.y)) * s);
}

fn tileLinkName(buf: []u8, prefix: []const u8, c: TileCoord) []const u8 {
    return std.fmt.bufPrint(buf, "tile_{s}_{d}_{d}", .{ prefix, c.x, c.y }) catch "tile";
}

fn tileFileName(buf: []u8, prefix: []const u8, c: TileCoord) []const u8 {
    return std.fmt.bufPrint(buf, "{s}-{d}-{d}.dfs", .{ prefix, c.x, c.y }) catch "tile.dfs";
}

pub const TileStreamer = struct {
    gpa: Allocator,
    active: [9]?TileCoord = @splat(null),
    last_center: ?TileCoord = null,

    pub fn init(gpa: Allocator) TileStreamer {
        return .{ .gpa = gpa };
    }

    pub fn reset(self: *TileStreamer) void {
        @memset(&self.active, null);
        self.last_center = null;
    }

    /// Ensure the 3×3 around `player_pos` is registered/summoned; drop tiles that left the ring.
    pub fn update(
        self: *TileStreamer,
        io: Io,
        links: *addon.LinkSet,
        state: *state_mod.StateStore,
        grid: model.TileGridDef,
        scene_path: ?[]const u8,
        player_pos: m.Vec3,
    ) void {
        const center = worldToTile(player_pos, grid.tile_size);
        if (self.last_center) |lc| {
            if (TileCoord.eql(lc, center)) {
                // Still summon anything that was registered but idle.
                self.summonActive(links, state);
                return;
            }
        }
        self.last_center = center;

        var wanted: [9]TileCoord = undefined;
        var wn: usize = 0;
        var dy: i32 = -1;
        while (dy <= 1) : (dy += 1) {
            var dx: i32 = -1;
            while (dx <= 1) : (dx += 1) {
                const c = TileCoord{ .x = center.x + dx, .y = center.y + dy };
                if (@abs(c.x) > grid.max_abs or @abs(c.y) > grid.max_abs) continue;
                wanted[wn] = c;
                wn += 1;
            }
        }

        // Drop tiles no longer wanted
        for (&self.active) |*slot| {
            if (slot.*) |c| {
                var keep = false;
                for (wanted[0..wn]) |w| {
                    if (TileCoord.eql(w, c)) {
                        keep = true;
                        break;
                    }
                }
                if (!keep) {
                    var name_buf: [64]u8 = undefined;
                    const name = tileLinkName(&name_buf, grid.prefix, c);
                    links.dropLink(name, state);
                    slot.* = null;
                }
            }
        }

        // Register + summon wanted tiles
        for (wanted[0..wn]) |c| {
            var already = false;
            for (self.active) |slot| {
                if (slot) |a| {
                    if (TileCoord.eql(a, c)) {
                        already = true;
                        break;
                    }
                }
            }
            if (!already) {
                self.registerTile(io, links, state, grid, scene_path, c);
                // Track in first empty slot
                for (&self.active) |*slot| {
                    if (slot.* == null) {
                        slot.* = c;
                        break;
                    }
                }
            }
            var name_buf: [64]u8 = undefined;
            const name = tileLinkName(&name_buf, grid.prefix, c);
            _ = links.summon(name, state);
        }
    }

    fn summonActive(self: *TileStreamer, links: *addon.LinkSet, state: *state_mod.StateStore) void {
        _ = self;
        _ = links;
        _ = state;
    }

    fn registerTile(
        self: *TileStreamer,
        io: Io,
        links: *addon.LinkSet,
        state: *state_mod.StateStore,
        grid: model.TileGridDef,
        scene_path: ?[]const u8,
        c: TileCoord,
    ) void {
        _ = self;
        var name_buf: [64]u8 = undefined;
        var file_buf: [64]u8 = undefined;
        const name = tileLinkName(&name_buf, grid.prefix, c);
        const file = tileFileName(&file_buf, grid.prefix, c);
        if (links.find(name) != null) return;

        const origin = tileOrigin(c, grid.tile_size);
        const half = grid.tile_size * 0.5;
        const al = model.AddonLink{
            .name = name,
            .label = file,
            .scene = file,
            .pos = origin,
            .rot = m.Vec3.zero,
            .min_load_sec = 0.35,
            .has_approach = true,
            .approach = .{
                .min_x = origin.x - half,
                .max_x = origin.x + half,
                .min_z = origin.z - half,
                .max_z = origin.z + half,
            },
        };
        // registerOne is private — use a public helper
        links.registerExternal(io, al, scene_path, state) catch {};
    }
};

test "worldToTile centre" {
    const c = worldToTile(m.Vec3.init(5, 0, -5), 80);
    try std.testing.expectEqual(@as(i32, 0), c.x);
    try std.testing.expectEqual(@as(i32, 0), c.y);
}

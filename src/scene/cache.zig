const std = @import("std");
const Allocator = std.mem.Allocator;
const model = @import("model.zig");
const mesh_gen = @import("mesh_gen.zig");
const eval = @import("evaluator.zig");
const dfs_parser = @import("dfs_parser.zig");

pub const CachedScene = struct {
    path: []u8,
    source_hash: u64,
    scene: model.Scene,
    compiled: eval.CompiledWorkspace,
    approx_bytes: usize,

    pub fn deinit(self: *CachedScene, gpa: Allocator) void {
        gpa.free(self.path);
        self.compiled.deinit();
        self.scene.deinit();
    }
};

pub fn estimateSceneBytes(scene: *const model.Scene, comp: *const eval.CompiledWorkspace) usize {
    return comp.vertices.len * @sizeOf(mesh_gen.Vertex) +
        comp.indices.len * @sizeOf(u32) +
        comp.runtime_nodes.len * @sizeOf(eval.RuntimeNode) +
        comp.screen_nodes.len * @sizeOf(u32) +
        comp.shadow_nodes.len * @sizeOf(u32) +
        comp.glow_nodes.len * @sizeOf(u32) +
        scene.materials.len * @sizeOf(model.Material) +
        scene.nodes.len * 256 +
        16 * 1024;
}

/// Bounded LRU cache for inactive scenes so back-and-forth room transitions stay fast
/// while keeping CPU RAM strictly capped (and GPU VRAM holding only the active scene).
pub const SceneCache = struct {
    gpa: Allocator,
    max_inactive: usize = 1,
    max_bytes: usize = 8 * 1024 * 1024,
    entries: std.ArrayList(CachedScene) = .empty,
    hits: usize = 0,
    misses: usize = 0,
    evictions: usize = 0,

    pub fn init(gpa: Allocator, max_inactive: usize, max_bytes: usize) SceneCache {
        return .{
            .gpa = gpa,
            .max_inactive = max_inactive,
            .max_bytes = max_bytes,
        };
    }

    pub fn deinit(self: *SceneCache) void {
        self.clear();
        self.entries.deinit(self.gpa);
    }

    pub fn clear(self: *SceneCache) void {
        for (self.entries.items) |*e| {
            e.deinit(self.gpa);
        }
        self.entries.clearRetainingCapacity();
    }

    pub fn count(self: *const SceneCache) usize {
        return self.entries.items.len;
    }

    pub fn totalBytes(self: *const SceneCache) usize {
        var sum: usize = 0;
        for (self.entries.items) |*e| sum += e.approx_bytes;
        return sum;
    }

    pub fn hashSource(source: []const u8) u64 {
        return std.hash.Wyhash.hash(0x53504143455f4446, source);
    }

    /// Pop a matching scene from the cache if present and its content hash matches disk.
    /// If the file changed on disk (hash mismatch), the stale entry is freed and null returned.
    pub fn take(
        self: *SceneCache,
        path: []const u8,
        expected_hash: u64,
    ) ?struct { scene: model.Scene, compiled: eval.CompiledWorkspace } {
        for (self.entries.items, 0..) |*e, idx| {
            if (std.mem.eql(u8, e.path, path)) {
                var removed = self.entries.orderedRemove(idx);
                if (removed.source_hash == expected_hash) {
                    self.gpa.free(removed.path);
                    self.hits += 1;
                    return .{
                        .scene = removed.scene,
                        .compiled = removed.compiled,
                    };
                } else {
                    removed.deinit(self.gpa);
                    self.misses += 1;
                    return null;
                }
            }
        }
        self.misses += 1;
        return null;
    }

    /// Store an outgoing scene in the bounded cache, or unload it immediately if over budget
    /// (or if `max_inactive == 0`), evicting oldest LRU entries first to stay within RAM limits.
    pub fn shelveOrUnload(
        self: *SceneCache,
        path: []const u8,
        source_hash: u64,
        scene_in: model.Scene,
        compiled_in: eval.CompiledWorkspace,
    ) void {
        var scene = scene_in;
        var compiled = compiled_in;

        self.invalidate(path);

        const approx = estimateSceneBytes(&scene, &compiled);
        if (self.max_inactive == 0 or approx > self.max_bytes or path.len == 0) {
            compiled.deinit();
            scene.deinit();
            self.evictions += 1;
            return;
        }

        while (self.entries.items.len >= self.max_inactive or
            (self.entries.items.len > 0 and self.totalBytes() + approx > self.max_bytes))
        {
            var oldest = self.entries.orderedRemove(0);
            oldest.deinit(self.gpa);
            self.evictions += 1;
        }

        const path_dup = self.gpa.dupe(u8, path) catch {
            compiled.deinit();
            scene.deinit();
            return;
        };

        self.entries.append(self.gpa, .{
            .path = path_dup,
            .source_hash = source_hash,
            .scene = scene,
            .compiled = compiled,
            .approx_bytes = approx,
        }) catch {
            self.gpa.free(path_dup);
            compiled.deinit();
            scene.deinit();
        };
    }

    pub fn invalidate(self: *SceneCache, path: []const u8) void {
        var i: usize = 0;
        while (i < self.entries.items.len) {
            if (std.mem.eql(u8, self.entries.items[i].path, path)) {
                var removed = self.entries.orderedRemove(i);
                removed.deinit(self.gpa);
            } else {
                i += 1;
            }
        }
    }
};

/// Resolve a portal target like `"corridor.dfs"` relative to the directory of `current_path_opt`
/// (defaulting to `"workspaces"`), while preserving explicit `"workspaces/..."` or absolute paths.
pub fn resolveScenePath(gpa: Allocator, current_path_opt: ?[]const u8, target: []const u8) ![]u8 {
    if (std.fs.path.isAbsolute(target) or std.mem.startsWith(u8, target, "workspaces/")) {
        return gpa.dupe(u8, target);
    }
    const base_dir = if (current_path_opt) |cp|
        (std.fs.path.dirname(cp) orelse "workspaces")
    else
        "workspaces";
    return std.fs.path.join(gpa, &.{ base_dir, target });
}

test "bounded scene cache hits on unchanged hash, invalidates on edit, and evicts oldest to save RAM" {
    const gpa = std.testing.allocator;
    var cache = SceneCache.init(gpa, 1, 4 * 1024 * 1024);
    defer cache.deinit();

    const src_a: [:0]const u8 =
        \\.{
        \\    .space = 1,
        \\    .name = "Room A",
        \\    .nodes = .{ .{ .shape = .{ .box = .{ .dim = .{ 1, 1, 1 } } } } },
        \\}
    ;
    const src_b: [:0]const u8 =
        \\.{
        \\    .space = 1,
        \\    .name = "Room B",
        \\    .nodes = .{ .{ .shape = .{ .sphere = .{ .r = 0.5 } } } },
        \\}
    ;

    const hash_a = SceneCache.hashSource(src_a);
    const hash_b = SceneCache.hashSource(src_b);

    const pa = try dfs_parser.parseScene(gpa, src_a, "a.dfs");
    const sc_a = pa.ok;
    const comp_a = try eval.compileWorkspace(gpa, &sc_a);
    cache.shelveOrUnload("workspaces/a.dfs", hash_a, sc_a, comp_a);
    try std.testing.expectEqual(@as(usize, 1), cache.count());

    // Shelving Room B with max_inactive = 1 evicts and frees Room A
    const pb = try dfs_parser.parseScene(gpa, src_b, "b.dfs");
    const sc_b = pb.ok;
    const comp_b = try eval.compileWorkspace(gpa, &sc_b);
    cache.shelveOrUnload("workspaces/b.dfs", hash_b, sc_b, comp_b);
    try std.testing.expectEqual(@as(usize, 1), cache.count());
    try std.testing.expectEqual(@as(usize, 1), cache.evictions);
    try std.testing.expect(cache.take("workspaces/a.dfs", hash_a) == null);

    // Room B hits cleanly when hash matches
    if (cache.take("workspaces/b.dfs", hash_b)) |hit| {
        const hs = hit.scene;
        const hc = hit.compiled;
        try std.testing.expectEqualStrings("Room B", hs.name);
        // Shelve back, then simulate disk edit with altered hash -> invalidated & freed
        cache.shelveOrUnload("workspaces/b.dfs", hash_b, hs, hc);
    } else return error.TestUnexpectedResult;

    try std.testing.expect(cache.take("workspaces/b.dfs", hash_b ^ 0x1234) == null);
    try std.testing.expectEqual(@as(usize, 0), cache.count());

    const resolved = try resolveScenePath(gpa, "workspaces/spaceship.dfs", "corridor.dfs");
    defer gpa.free(resolved);
    try std.testing.expectEqualStrings("workspaces/corridor.dfs", resolved);
}

test "3-room journey (office <-> corridor <-> bulkhead) caps inactive RAM and evicts oldest cleanly" {
    const gpa = std.testing.allocator;
    var cache = SceneCache.init(gpa, 1, 8 * 1024 * 1024);
    defer cache.deinit();

    const office_src: [:0]const u8 =
        \\.{
        \\    .space = 1,
        \\    .name = "Spaceship Workstation // Bay 04",
        \\    .spawns = .{ .from_corridor = .{ .mode = .seated, .pos = .{ 0, 1.25, 1.24 } } },
        \\    .controls = .{ .{ .name = "to_corr", .target_scene = "corridor.dfs", .target_spawn = .from_office } },
        \\    .nodes = .{ .{ .shape = .{ .box = .{ .dim = .{ 1, 1, 1 } } } } },
        \\}
    ;
    const corridor_src: [:0]const u8 =
        \\.{
        \\    .space = 1,
        \\    .name = "Deck B // Sector Corridor",
        \\    .spawns = .{
        \\        .from_office = .{ .mode = .walk, .pos = .{ 0.44, 1.56, 4.48 }, .yaw = 23.0 },
        \\        .from_bulkhead = .{ .mode = .walk, .pos = .{ 0.0, 1.56, -5.55 }, .yaw = 180.0 },
        \\    },
        \\    .controls = .{
        \\        .{ .name = "to_office", .target_scene = "spaceship.dfs", .target_spawn = .from_corridor },
        \\        .{ .name = "to_bulkhead", .target_scene = "bulkhead.dfs", .target_spawn = .from_corridor },
        \\    },
        \\    .nodes = .{ .{ .shape = .{ .cylinder = .{ .r = 0.5, .h = 2.0 } } } },
        \\}
    ;
    const bulkhead_src: [:0]const u8 =
        \\.{
        \\    .space = 1,
        \\    .name = "Sector B-North // Pressure Bulkhead",
        \\    .spawns = .{ .from_corridor = .{ .mode = .walk, .pos = .{ 0.28, 1.58, 2.35 }, .yaw = 14.0 } },
        \\    .controls = .{ .{ .name = "to_corr", .target_scene = "corridor.dfs", .target_spawn = .from_bulkhead } },
        \\    .nodes = .{ .{ .shape = .{ .bevel_box = .{ .dim = .{ 2, 2, 0.2 }, .bevel = 0.02 } } } },
        \\}
    ;

    const h_off = SceneCache.hashSource(office_src);
    const h_cor = SceneCache.hashSource(corridor_src);
    const h_blk = SceneCache.hashSource(bulkhead_src);

    // 1. Start in Office -> enter Corridor (shelves Office; cache = [Office])
    const sc_off_1 = (try dfs_parser.parseScene(gpa, office_src, "spaceship.dfs")).ok;
    const cp_off_1 = try eval.compileWorkspace(gpa, &sc_off_1);
    const sc_cor_1 = (try dfs_parser.parseScene(gpa, corridor_src, "corridor.dfs")).ok;
    const cp_cor_1 = try eval.compileWorkspace(gpa, &sc_cor_1);
    cache.shelveOrUnload("workspaces/spaceship.dfs", h_off, sc_off_1, cp_off_1);
    try std.testing.expectEqual(@as(usize, 1), cache.count());
    try std.testing.expectEqual(@as(usize, 0), cache.evictions);

    // 2. Walk to North Bulkhead -> enter Bulkhead (shelves Corridor, evicts & frees Office!)
    try std.testing.expect(cache.take("workspaces/bulkhead.dfs", h_blk) == null);
    const sc_blk_1 = (try dfs_parser.parseScene(gpa, bulkhead_src, "bulkhead.dfs")).ok;
    const cp_blk_1 = try eval.compileWorkspace(gpa, &sc_blk_1);
    cache.shelveOrUnload("workspaces/corridor.dfs", h_cor, sc_cor_1, cp_cor_1);
    try std.testing.expectEqual(@as(usize, 1), cache.count());
    try std.testing.expectEqual(@as(usize, 1), cache.evictions);

    // 3. Return Bulkhead -> Corridor (hits cached Corridor, shelves Bulkhead!)
    const hit_cor = cache.take("workspaces/corridor.dfs", h_cor) orelse return error.TestUnexpectedResult;
    const active_cor_sc = hit_cor.scene;
    const active_cor_cp = hit_cor.compiled;
    try std.testing.expect(active_cor_sc.findSpawn("from_bulkhead") != null);
    cache.shelveOrUnload("workspaces/bulkhead.dfs", h_blk, sc_blk_1, cp_blk_1);
    try std.testing.expectEqual(@as(usize, 1), cache.count());
    try std.testing.expectEqual(@as(usize, 1), cache.hits);

    // 4. Return Corridor -> Office (Office was evicted earlier -> miss, reloads Office, evicts Bulkhead!)
    try std.testing.expect(cache.take("workspaces/spaceship.dfs", h_off) == null);
    var active_off_sc = (try dfs_parser.parseScene(gpa, office_src, "spaceship.dfs")).ok;
    var active_off_cp = try eval.compileWorkspace(gpa, &active_off_sc);
    cache.shelveOrUnload("workspaces/corridor.dfs", h_cor, active_cor_sc, active_cor_cp);
    try std.testing.expectEqual(@as(usize, 1), cache.count());
    try std.testing.expectEqual(@as(usize, 2), cache.evictions);
    try std.testing.expect(cache.totalBytes() <= cache.max_bytes);

    active_off_cp.deinit();
    active_off_sc.deinit();
}

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const m = @import("math.zig");
const Camera = @import("camera.zig").Camera;
const gpu = @import("render/gpu.zig");
const Renderer = @import("render/renderer.zig").Renderer;
const FontAtlas = @import("ui/font.zig").FontAtlas;
const dfs_parser = @import("scene/dfs_parser.zig");
const eval = @import("scene/evaluator.zig");
const protocol_mod = @import("protocol.zig");
const save_mod = @import("save.zig");
const inventory_mod = @import("inventory.zig");
const addon_mod = @import("scene/addon.zig");

pub const HeadlessCtx = opaque {};
pub extern fn df_headless_create(width: c_int, height: c_int) ?*HeadlessCtx;
pub extern fn df_headless_fbo(ctx: ?*const HeadlessCtx) u32;
pub extern fn df_headless_save_png(ctx: ?*const HeadlessCtx, path: [*:0]const u8, out_mean_luma: ?*f32) bool;
pub extern fn df_headless_gl_finish() void;
pub extern fn df_headless_destroy(ctx: ?*HeadlessCtx) void;

pub const BenchOptions = struct {
    scene_path: []const u8,
    shot_path: ?[]const u8 = null,
    save_path: ?[]const u8 = null,
    seconds: f64 = 2.0,
    width: c_int = 1600,
    height: c_int = 1000,
};

pub fn runHeadless(gpa: Allocator, io: Io, opts: BenchOptions) !u8 {
    gpu.df_time_setup();

    const hctx = df_headless_create(opts.width, opts.height) orelse {
        std.debug.print("space: failed to create headless EGL 4.3 context\n", .{});
        return 1;
    };
    defer df_headless_destroy(hctx);

    var atlas = FontAtlas.build("JetBrains Mono", 40, 1024) orelse
        FontAtlas.build("monospace", 40, 1024) orelse
        FontAtlas.build("sans-serif", 40, 1024) orelse {
        std.debug.print("space: failed to build font atlas\n", .{});
        return 1;
    };
    defer atlas.deinit();

    var renderer = Renderer{};
    if (!renderer.init(&atlas)) return 1;
    defer renderer.deinit();

    const src = try Io.Dir.cwd().readFileAllocOptions(io, opts.scene_path, gpa, .limited(4 * 1024 * 1024), .of(u8), 0);
    defer gpa.free(src);

    var parsed = try dfs_parser.parseScene(gpa, src, opts.scene_path);
    var sc = switch (parsed) {
        .ok => |s| s,
        .err => |*e| {
            defer e.deinit();
            std.debug.print("{s}\n", .{e.diag.message});
            return 1;
        },
    };
    defer sc.deinit();

    var comp = try eval.compileWorkspace(gpa, &sc);
    defer comp.deinit();

    if (!renderer.uploadWorkspaceMesh(comp.vertices, comp.indices)) return 1;

    var cam = Camera{};
    cam.setFromSpec(sc.camera, true);

    var frame = eval.FrameState.init(gpa);
    defer frame.deinit();

    var state = protocol_mod.StateStore.init(gpa);
    defer state.deinit();
    var inv = inventory_mod.Inventory.init(gpa);
    defer inv.deinit();
    var empty_links = addon_mod.LinkSet.init(gpa);
    defer empty_links.deinit();
    if (opts.save_path) |svp| {
        _ = save_mod.loadStateFromDisk(gpa, io, svp, &state) catch false;
        inv.configureSavePath(svp) catch {};
        _ = inv.loadFromDisk(io) catch false;
        if (inv.batched_vertices.items.len > 0) {
            _ = renderer.uploadItemMesh(inv.batched_vertices.items, inv.batched_indices.items);
        }
    }
    try protocol_mod.seedSceneDefaults(&sc, &state);

    if (opts.shot_path) |sp| {
        try frame.evaluateWithState(&sc, &comp, &atlas, cam.basis(), 2.4, &state);
        inv.evaluateFrame(
            opts.scene_path,
            &empty_links,
            cam.basis(),
            null,
            0.0,
            0.0,
            false,
            false,
            2.4,
            &atlas,
            &frame,
        );
        renderer.render(
            df_headless_fbo(hctx),
            opts.width,
            opts.height,
            @floatFromInt(opts.width),
            @floatFromInt(opts.height),
            cam.basis(),
            &sc.environment,
            &frame,
            .{
                .item_nodes = inv.node_gpus.items,
                .item_mats = inv.mat_gpus.items,
            },
            2.4,
            &.{},
        );
        df_headless_gl_finish();

        const sp_z = try gpa.allocSentinel(u8, sp.len, 0);
        defer gpa.free(sp_z);
        @memcpy(sp_z, sp);
        var luma: f32 = 0;
        if (!df_headless_save_png(hctx, sp_z.ptr, &luma)) {
            std.debug.print("space: failed to write screenshot '{s}'\n", .{sp});
            return 1;
        }
        std.debug.print("space: saved '{s}' ({d}x{d}, {d} tris, {d} quads, luma={d:.3})\n", .{
            sp, opts.width, opts.height, comp.triangleCount(), frame.world_quads.items.len, luma,
        });
        return 0;
    }

    // Warmup 4 frames
    for (0..4) |wi| {
        const wt: f32 = @as(f32, @floatFromInt(wi)) * 0.016;
        try frame.evaluate(&sc, &comp, &atlas, cam.basis(), wt);
        renderer.render(
            df_headless_fbo(hctx),
            opts.width,
            opts.height,
            @floatFromInt(opts.width),
            @floatFromInt(opts.height),
            cam.basis(),
            &sc.environment,
            &frame,
            .{},
            wt,
            &.{},
        );
    }
    df_headless_gl_finish();

    const start_s = gpu.df_time_sec();
    var frames: usize = 0;
    var gpu_ms_sum: f64 = 0.0;
    var gpu_samples: usize = 0;

    while (gpu.df_time_sec() - start_s < opts.seconds) {
        const t: f32 = @floatCast(gpu.df_time_sec() - start_s);
        try frame.evaluate(&sc, &comp, &atlas, cam.basis(), t);
        renderer.render(
            df_headless_fbo(hctx),
            opts.width,
            opts.height,
            @floatFromInt(opts.width),
            @floatFromInt(opts.height),
            cam.basis(),
            &sc.environment,
            &frame,
            .{},
            t,
            &.{},
        );
        const gms = renderer.lastGpuMs();
        if (gms > 0.001) {
            gpu_ms_sum += gms;
            gpu_samples += 1;
        }
        frames += 1;
    }
    df_headless_gl_finish();
    const elapsed = gpu.df_time_sec() - start_s;
    const avg_fps = @as(f64, @floatFromInt(frames)) / @max(elapsed, 1e-4);
    const avg_gpu = if (gpu_samples > 0) gpu_ms_sum / @as(f64, @floatFromInt(gpu_samples)) else 0.0;

    std.debug.print(
        "bench: {s} | {s} | {d}x{d} ({d}x MSAA) | {d} tris | {d} quads | {d:.1} FPS ({d:.3} ms/f) | GPU {d:.3} ms\n",
        .{
            opts.scene_path,
            renderer.renderer_name,
            opts.width,
            opts.height,
            renderer.active_samples,
            comp.triangleCount(),
            frame.world_quads.items.len,
            avg_fps,
            1000.0 / @max(avg_fps, 0.1),
            avg_gpu,
        },
    );
    return 0;
}

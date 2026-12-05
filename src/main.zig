const std = @import("std");
const host = @import("platform/host.zig");
const audio = @import("platform/audio.zig");
const App = @import("app.zig").App;
const bench = @import("bench.zig");
const save_mod = @import("save.zig");

fn cbRealize(ud: ?*anyopaque) callconv(.c) void {
    const app: *App = @ptrCast(@alignCast(ud.?));
    app.onRealize();
}

fn cbUnrealize(ud: ?*anyopaque) callconv(.c) void {
    const app: *App = @ptrCast(@alignCast(ud.?));
    app.onUnrealize();
}

fn cbRender(ud: ?*anyopaque, info: *const host.FrameInfo) callconv(.c) void {
    const app: *App = @ptrCast(@alignCast(ud.?));
    app.onRender(info);
}

fn cbEvent(ud: ?*anyopaque, ev: *const host.Event) callconv(.c) void {
    const app: *App = @ptrCast(@alignCast(ud.?));
    app.onEvent(ev);
}

fn cbOpenFile(ud: ?*anyopaque, path_z: [*:0]const u8) callconv(.c) void {
    const app: *App = @ptrCast(@alignCast(ud.?));
    app.requestSceneFile(std.mem.span(path_z));
}

fn cbStyleChanged(ud: ?*anyopaque, style: *const host.HostStyle) callconv(.c) void {
    const app: *App = @ptrCast(@alignCast(ud.?));
    app.onStyleChanged(style);
}

pub fn main(init: std.process.Init) !u8 {
    const gpa = init.gpa;
    const args_vec = init.minimal.args.vector;

    var bench_mode = false;
    var shot_path: ?[]const u8 = null;
    var scene_arg: ?[]const u8 = null;
    var bench_sec: f64 = 2.0;
    var width: c_int = 1600;
    var height: c_int = 1000;

    var ai: usize = 1;
    while (ai < args_vec.len) : (ai += 1) {
        const arg = std.mem.span(args_vec[ai]);
        if (std.mem.eql(u8, arg, "--bench")) {
            bench_mode = true;
            if (ai + 1 < args_vec.len and !std.mem.startsWith(u8, std.mem.span(args_vec[ai + 1]), "--")) {
                ai += 1;
                scene_arg = std.mem.span(args_vec[ai]);
            }
        } else if (std.mem.eql(u8, arg, "--shot") and ai + 1 < args_vec.len) {
            ai += 1;
            shot_path = std.mem.span(args_vec[ai]);
        } else if (std.mem.eql(u8, arg, "--seconds") and ai + 1 < args_vec.len) {
            ai += 1;
            bench_sec = std.fmt.parseFloat(f64, std.mem.span(args_vec[ai])) catch 2.0;
        } else if (std.mem.eql(u8, arg, "--width") and ai + 1 < args_vec.len) {
            ai += 1;
            width = std.fmt.parseInt(c_int, std.mem.span(args_vec[ai]), 10) catch 1600;
        } else if (std.mem.eql(u8, arg, "--height") and ai + 1 < args_vec.len) {
            ai += 1;
            height = std.fmt.parseInt(c_int, std.mem.span(args_vec[ai]), 10) catch 1000;
        } else if (!std.mem.startsWith(u8, arg, "-")) {
            scene_arg = arg;
        }
    }

    const save_path = try save_mod.resolveSavePathFromEnv(gpa, init.environ_map);
    defer gpa.free(save_path);

    if (bench_mode or shot_path != null) {
        const sp = scene_arg orelse "workspaces/spaceship.dfs";
        return bench.runHeadless(gpa, init.io, .{
            .scene_path = sp,
            .shot_path = shot_path,
            .save_path = if (shot_path != null) save_path else null,
            .seconds = bench_sec,
            .width = width,
            .height = height,
        });
    }

    var app = try App.initWithSave(gpa, init.io, scene_arg, save_path);
    defer app.deinit();

    host.df_gamepad_init();
    defer host.df_gamepad_shutdown();
    audio.init();
    defer audio.shutdown();

    // Pass only argv[0] to GApplication so all CLI args/flags are owned cleanly by Zig
    var c_argv = [2][*c]u8{
        if (args_vec.len > 0) @constCast(@ptrCast(args_vec[0])) else null,
        null,
    };

    const cbs = host.Callbacks{
        .user_data = &app,
        .on_realize = cbRealize,
        .on_unrealize = cbUnrealize,
        .on_render = cbRender,
        .on_event = cbEvent,
        .on_open_file = cbOpenFile,
        .on_style_changed = cbStyleChanged,
    };

    const status = host.df_host_run(1, &c_argv, &cbs, &app.host_handle);
    return @intCast(@max(status, 0));
}

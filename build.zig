const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const exe_mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });

    exe_mod.addIncludePath(b.path("vendor"));
    exe_mod.addIncludePath(b.path("src/c"));

    const c_flags: []const []const u8 = &.{
        "-std=c11",
        "-Wall",
        "-Wextra",
        "-Wno-unused-parameter",
    };

    exe_mod.addCSourceFile(.{
        .file = b.path("vendor/sokol_impl.c"),
        .flags = &.{"-std=c11"},
    });
    exe_mod.addCSourceFiles(.{
        .files = &.{
            "vendor/wayland/pointer-constraints-unstable-v1-protocol.c",
            "vendor/wayland/relative-pointer-unstable-v1-protocol.c",
        },
        .flags = &.{"-std=c11"},
    });
    exe_mod.addCSourceFiles(.{
        .files = &.{
            "src/c/gpu_bridge.c",
            "src/c/gtk_bridge.c",
            "src/c/gamepad_bridge.c",
            "src/c/font_bridge.c",
            "src/c/audio_bridge.c",
            "src/c/egl_headless.c",
        },
        .flags = c_flags,
    });

    exe_mod.linkSystemLibrary("gtk4", .{});
    exe_mod.linkSystemLibrary("libadwaita-1", .{});
    exe_mod.linkSystemLibrary("manette-0.2", .{});
    exe_mod.linkSystemLibrary("wayland-client", .{});
    exe_mod.linkSystemLibrary("egl", .{});
    exe_mod.linkSystemLibrary("epoxy", .{});
    exe_mod.linkSystemLibrary("freetype2", .{});
    exe_mod.linkSystemLibrary("fontconfig", .{});
    exe_mod.linkSystemLibrary("png", .{});
    exe_mod.linkSystemLibrary("m", .{});

    const exe = b.addExecutable(.{
        .name = "space",
        .root_module = exe_mod,
    });
    b.installArtifact(exe);

    b.installDirectory(.{
        .source_dir = b.path("workspaces"),
        .install_dir = .{ .custom = "share/space/workspaces" },
        .install_subdir = "",
    });

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    run_cmd.addPassthruArgs();
    const run_step = b.step("run", "Run Space 3D Workstation");
    run_step.dependOn(&run_cmd.step);

    // Pure-Zig unit tests (no display server required)
    const test_mod = b.createModule(.{
        .root_source_file = b.path("src/tests.zig"),
        .target = target,
        .optimize = optimize,
    });
    const unit_tests = b.addTest(.{
        .name = "space-tests",
        .root_module = test_mod,
    });
    const run_unit_tests = b.addRunArtifact(unit_tests);
    const test_step = b.step("test", "Run unit tests");
    test_step.dependOn(&run_unit_tests.step);

    // Headless EGL 4.3 GPU smoke & multi-angle screenshot runner
    const lib_mod = b.createModule(.{
        .root_source_file = b.path("src/lib.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    const headless_mod = b.createModule(.{
        .root_source_file = b.path("tests/headless.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "space_lib", .module = lib_mod },
        },
    });
    headless_mod.addIncludePath(b.path("vendor"));
    headless_mod.addIncludePath(b.path("src/c"));
    headless_mod.addCSourceFile(.{
        .file = b.path("vendor/sokol_impl.c"),
        .flags = &.{"-std=c11"},
    });
    headless_mod.addCSourceFiles(.{
        .files = &.{
            "src/c/gpu_bridge.c",
            "src/c/font_bridge.c",
            "src/c/audio_bridge.c",
            "src/c/egl_headless.c",
        },
        .flags = c_flags,
    });
    headless_mod.linkSystemLibrary("egl", .{});
    headless_mod.linkSystemLibrary("epoxy", .{});
    headless_mod.linkSystemLibrary("freetype2", .{});
    headless_mod.linkSystemLibrary("fontconfig", .{});
    headless_mod.linkSystemLibrary("png", .{});
    headless_mod.linkSystemLibrary("m", .{});

    const headless_exe = b.addExecutable(.{
        .name = "space-headless",
        .root_module = headless_mod,
    });
    b.installArtifact(headless_exe);

    const run_smoke = b.addRunArtifact(headless_exe);
    run_smoke.addPassthruArgs();
    const smoke_step = b.step("smoke", "Run headless GPU rendering smoke & multi-angle render test");
    smoke_step.dependOn(&run_smoke.step);
}

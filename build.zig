const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // Display backend and OpenGL version forwarded to vgame → raylib's GLFW.
    const DisplayBackend = enum { x11, wayland, both };
    const display_backend = b.option(DisplayBackend, "linux_display_backend", "Linux display backend: x11, wayland, or both") orelse .x11;

    const OpenglVersion = enum { auto, gl_1_1, gl_2_1, gl_3_3, gl_4_3, gles_2, gles_3 };
    const opengl_version = b.option(OpenglVersion, "opengl_version", "OpenGL API version (auto = desktop GL)") orelse .auto;

    const vgame_dep = b.dependency("vgame", .{
        .target = target,
        .optimize = optimize,
        .linux_display_backend = @tagName(display_backend),
        .opengl_version = @tagName(opengl_version),
    });
    const vgame = vgame_dep.module("vgame");
    const raylib_artifact = vgame_dep.artifact("raylib");

    const exe = b.addExecutable(.{
        .name = "zigtempest",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    exe.linkLibrary(raylib_artifact);
    exe.linkSystemLibrary("Xtst"); // harness inject-key (XTEST)
    exe.root_module.addImport("vgame", vgame);

    const run_cmd = b.addRunArtifact(exe);
    const run_step = b.step("run", "Run ZigTempest");
    run_step.dependOn(&run_cmd.step);

    const unit_tests = b.addTest(.{ .root_module = exe.root_module });
    unit_tests.linkLibrary(raylib_artifact);
    const test_step = b.step("test", "Run unit tests");
    test_step.dependOn(&b.addRunArtifact(unit_tests).step);

    b.installArtifact(exe);
}
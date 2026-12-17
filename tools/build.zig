//! Keep offline simulation builds independent of platform-specific tools.
const std = @import("std");

pub fn install(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.Optimize, dev: bool) void {
    const mod = b.createModule(.{
        .root_source_file = b.path("native/tools_main.zig"),
        .target = target,
        .optimize = optimize,
    });
    if (target.result.os.tag == .windows) mod.linkSystemLibrary("ucrtbase", .{ .use_pkg_config = .no });
    const exe = b.addExecutable(.{
        .name = if (dev) "popcount-tools-dev" else "popcount-tools",
        .use_llvm = if (dev) false else null,
        .root_module = mod,
    });
    const cli = b.addInstallArtifact(exe, .{ .dest_dir = .{ .override = .prefix }, .pdb_dir = .disabled });
    b.step("tools", "Build the optional local companion and reference utilities").dependOn(&cli.step);
    const tests = b.addTest(.{
        .name = "tool-protocol",
        .use_llvm = if (dev) false else null,
        .root_module = mod,
    });
    const run = b.addRunArtifact(tests);
    b.step("check-tools", "Exercise the local protocols without opening the game").dependOn(&run.step);
}

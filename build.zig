const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const headless = b.option(bool, "headless", "Use no-op stub backend without linking OS tray libraries") orelse false;

    const opts = b.addOptions();
    opts.addOption(bool, "zig_tray_headless", headless);

    // Public module imported by consumers as `@import("zig_tray")`.
    const mod = b.addModule("zig_tray", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });
    mod.addOptions("zig_tray_options", opts);
    if (!headless) linkPlatform(mod, target);

    const lib = b.addLibrary(.{
        .name = "zig_tray",
        .root_module = mod,
        .linkage = .static,
    });
    b.installArtifact(lib);

    const tests = b.addTest(.{
        .name = "zig-tray-tests",
        .root_module = mod,
    });
    const run_tests = b.addRunArtifact(tests);
    b.step("test", "Run unit tests").dependOn(&run_tests.step);

    const example_mod = b.createModule(.{
        .root_source_file = b.path("examples/basic.zig"),
        .target = target,
        .optimize = optimize,
    });
    example_mod.addImport("zig_tray", mod);
    const example_exe = b.addExecutable(.{
        .name = "zig-tray-example",
        .root_module = example_mod,
    });
    const install_example = b.addInstallArtifact(example_exe, .{});
    const example_step = b.step("example", "Build and install the basic example");
    example_step.dependOn(&install_example.step);
}

/// Link the native system-tray libraries required by `target`.
pub fn linkPlatform(mod: *std.Build.Module, target: std.Build.ResolvedTarget) void {
    mod.link_libc = true;
    switch (target.result.os.tag) {
        .macos => {
            mod.linkFramework("Cocoa", .{});
            mod.linkFramework("UserNotifications", .{});
        },
        .windows => {
            mod.linkSystemLibrary("user32", .{ .use_pkg_config = .no });
            mod.linkSystemLibrary("shell32", .{ .use_pkg_config = .no });
            mod.linkSystemLibrary("gdi32", .{ .use_pkg_config = .no });
        },
        .linux => {
            if (target.result.abi != .android) {
                mod.linkSystemLibrary("dbus-1", .{});
            }
        },
        else => {},
    }
}

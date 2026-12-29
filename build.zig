const std = @import("std");

/// Wayland protocols the shell speaks beyond the core ones libwayland-client
/// ships. Each is turned into its interface tables by `wayland-scanner` at
/// build time; the requests themselves are marshalled by hand in `platform/wl.zig`.
const protocols = [_][]const u8{
    "wlr-layer-shell-unstable-v1",
    "xdg-shell", // layer-shell's get_popup names xdg_popup
    "viewporter",
    "fractional-scale-v1",
    "cursor-shape-v1",
    "tablet-v2", // cursor-shape's get_tablet_tool_v2 names zwp_tablet_tool_v2
    "idle-inhibit-unstable-v1",
    "ext-session-lock-v1",
};

/// The folders of `src`, and what each may use. An import that isn't here
/// doesn't compile, so the services can't draw, the pieces in `ui` work with
/// whatever they're given, and the lock can't break with a panel.
const Layer = enum { platform, draw, services, ui, shell, lock };
const uses = std.enums.directEnumArray(Layer, []const Layer, 0, .{
    .platform = &.{},
    .draw = &.{.platform},
    .services = &.{ .platform, .draw },
    .ui = &.{ .platform, .draw },
    .shell = &.{ .platform, .draw, .services, .ui },
    .lock = &.{ .platform, .draw, .services },
});

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const test_step = b.step("test", "Run unit tests");

    var layers: std.EnumArray(Layer, *std.Build.Module) = .initUndefined();
    for (std.enums.values(Layer)) |layer| {
        const mod = b.createModule(.{
            .root_source_file = b.path(b.fmt("src/{t}/root.zig", .{layer})),
            .target = target,
            .optimize = optimize,
            .strip = optimize != .debug,
            .link_libc = true,
        });
        for (uses[@backingInt(layer)]) |other| mod.addImport(@tagName(other), layers.get(other));
        layers.set(layer, mod);
    }

    const platform = layers.get(.platform);
    for (protocols) |name| {
        const gen = b.addSystemCommand(&.{ "wayland-scanner", "private-code" });
        gen.addFileArg(b.path(b.fmt("protocols/{s}.xml", .{name})));
        platform.addCSourceFile(.{ .file = gen.addOutputFileArg(b.fmt("{s}.c", .{name})), .flags = &.{} });
    }
    for ([_][]const u8{ "wayland-client", "libsystemd", "xkbcommon" }) |lib| platform.linkSystemLibrary(lib, .{});

    const ft = b.addTranslateC(.{
        .root_source_file = b.path("src/draw/ft.h"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    ft.addSystemIncludePath(.{ .cwd_relative = "/usr/include/freetype2" });
    layers.get(.draw).addImport("ft", ft.createModule());
    layers.get(.draw).linkSystemLibrary("freetype2", .{});

    layers.get(.services).addCSourceFile(.{ .file = b.path("src/services/volume.c"), .flags = &.{"-Wall"} });
    layers.get(.services).linkSystemLibrary("libpulse", .{});

    const test_pam = b.option([]const u8, "test-pam", "FOR TESTS ONLY: check passwords with the rules in this folder");
    if (test_pam) |dir| std.debug.print("\n!!! TEST BUILD: ANYONE CAN UNLOCK IT. Passwords are checked with {s}. Never install this.\n\n", .{dir});
    const options = b.addOptions();
    options.addOption(?[]const u8, "test_pam", test_pam);
    layers.get(.lock).addOptions("options", options);
    layers.get(.lock).linkSystemLibrary("pam", .{});

    const main = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .strip = optimize != .debug,
        .imports = &.{
            .{ .name = "shell", .module = layers.get(.shell) },
            .{ .name = "lock", .module = layers.get(.lock) },
        },
    });
    const exe = b.addExecutable(.{ .name = "corner", .root_module = main });
    b.installArtifact(exe);

    const run = b.addRunArtifact(exe);
    run.addPassthruArgs();
    b.step("run", "Run the shell on the live compositor").dependOn(&run.step);

    for (std.enums.values(Layer)) |layer| {
        const tests = b.addTest(.{ .name = @tagName(layer), .root_module = layers.get(layer) });
        test_step.dependOn(&b.addRunArtifact(tests).step);
    }
}

//! `corner open calendar` asks the running shell to open a panel, so a
//! keyboard shortcut can do what a click on the bar does. `corner wallpaper`
//! goes the same way.
const std = @import("std");
const c = @import("platform").c;
const globals = @import("platform").globals;
const dbus = @import("platform").dbus;
const niri = @import("services").niri;
const panels = @import("panels.zig");
const wallpaper = @import("wallpaper.zig");

const NAME = "org.jd.Corner";
const PATH = "/org/jd/Corner";
/// ENODEV. The bus carries it back to whoever asked.
const NO_SCREEN = 19;

/// Needs `dbus.start`.
pub fn start() void {
    const b = dbus.session orelse return;
    _ = dbus.sd_bus_add_object(b, null, PATH, handle, null);
    if (dbus.sd_bus_request_name(b, NAME, dbus.TAKE_TURNS) < 0) std.log.err("shortcuts can't reach the shell", .{});
}

fn handle(m: *dbus.Message, _: ?*anyopaque, _: ?*dbus.Error) callconv(.c) c_int {
    if (dbus.sd_bus_message_is_method_call(m, NAME, "Wallpaper") > 0) {
        var file: [*:0]const u8 = "";
        var on: [*:0]const u8 = "";
        const r = dbus.sd_bus_message_read(m, "ss", &file, &on);
        if (r < 0) return r;
        if (!wallpaper.set(std.mem.span(file), if (on[0] == 0) null else std.mem.span(on))) return -NO_SCREEN;
        return dbus.sd_bus_reply_method_return(m, null);
    }
    if (dbus.sd_bus_message_is_method_call(m, NAME, "Open") <= 0) return 0;
    var name: [*:0]const u8 = "";
    const r = dbus.sd_bus_message_read(m, "s", &name);
    if (r < 0) return r;

    if (std.meta.stringToEnum(panels.Kind, std.mem.span(name))) |kind| {
        if (globals.outputNamed(niri.focusedOutput())) |o| panels.toggle(kind, o, null);
    }
    return dbus.sd_bus_reply_method_return(m, null);
}

/// What `corner open NAME` does.
pub fn askToOpen(name: [:0]const u8) !void {
    if (std.meta.stringToEnum(panels.Kind, name) == null) {
        std.debug.print("Unknown panel \"{s}\". There are:", .{name});
        for (std.meta.fieldNames(panels.Kind)) |n| std.debug.print(" {s}", .{n});
        std.debug.print("\n", .{});
        return error.UnknownPanel;
    }
    try ask("Open", "s", .{name.ptr});
}

/// What `corner wallpaper FILE OUTPUT` does. An empty output means all.
pub fn askForWallpaper(file: [:0]const u8, output: [:0]const u8) !void {
    var full: [4096]u8 = undefined;
    const path = c.realpath(file, &full) orelse {
        std.debug.print("There is no file {s}\n", .{file});
        return error.NoFile;
    };
    try ask("Wallpaper", "ss", .{ path, output.ptr });
}

fn ask(what: [*:0]const u8, types: [*:0]const u8, args: anytype) !void {
    dbus.connect();
    const b = dbus.session orelse return error.NoSessionBus;
    const r = @call(.auto, dbus.sd_bus_call_method, .{ b, NAME, PATH, NAME, what, null, null, types } ++ args);
    if (r < 0) {
        std.debug.print("{s}\n", .{if (r == -NO_SCREEN) "There is no such screen. `niri msg outputs` lists them." else "Corner isn't running."});
        return error.Refused;
    }
}

//! The colours of the theme that was chosen, or the person's own two in their
//! place. The system's setting decides between dark and light.
const std = @import("std");
const Color = @import("canvas.zig").Color;
const tint = @import("tint.zig");
const config = @import("platform").config;
const dbus = @import("platform").dbus;
const loop = @import("platform").loop;
const job = @import("platform").job;

pub const Theme = struct {
    surface: Color,
    raised: Color,
    hover: Color,
    on: Color,
    muted: Color,
    primary: Color,
    on_primary: Color,
    secondary: Color,
    green: Color,
    red: Color,
};

const Pair = struct { dark: Theme, light: Theme };

const sky_ember: Pair = .{ .dark = .{
    .surface = .hex(0x10131b),
    .raised = .hex(0x1b202c),
    .hover = .hex(0x2a3040),
    .on = .hex(0xeff1f7),
    .muted = .hex(0xa6aec0),
    .primary = .hex(0x8ab8ff),
    .on_primary = .hex(0x09162a),
    .secondary = .hex(0xff9d73),
    .green = .hex(0x7fe0b8),
    .red = .hex(0xff9a8f),
}, .light = .{
    .surface = .hex(0xf2f4f9),
    .raised = .hex(0xffffff),
    .hover = .hex(0xdfe4ee),
    .on = .hex(0x141823),
    .muted = .hex(0x555e72),
    .primary = .hex(0x3e68a9),
    .on_primary = .hex(0xffffff),
    .secondary = .hex(0xaa5026),
    .green = .hex(0x1f7a5a),
    .red = .hex(0xb3261e),
} };

/// Its own light accents are too pale to read, so those are deeper here.
const vesper: Pair = .{ .dark = .{
    .surface = .hex(0x0c0c0c),
    .raised = .hex(0x1c1c1c),
    .hover = .hex(0x282828),
    .on = .hex(0xffffff),
    .muted = .hex(0xa0a0a0),
    .primary = .hex(0xffc799),
    .on_primary = .hex(0x000000),
    .secondary = .hex(0x99ffe4),
    .green = .hex(0x99ffe4),
    .red = .hex(0xff8080),
}, .light = .{
    .surface = .hex(0xf2f2f2),
    .raised = .hex(0xffffff),
    .hover = .hex(0xe0e0e0),
    .on = .hex(0x0c0c0c),
    .muted = .hex(0x505050),
    .primary = .hex(0x9a5518),
    .on_primary = .hex(0xffffff),
    .secondary = .hex(0x00705a),
    .green = .hex(0x00705a),
    .red = .hex(0xb3261e),
} };

fn pairOf(name: config.Theme) Pair {
    return switch (name) {
        .sky_ember => sky_ember,
        .vesper => vesper,
    };
}

/// Also for what is drawn on black, or on white, in either.
pub var dark = sky_ember.dark;
pub var light = sky_ember.light;

pub var is_dark = true;
/// Called when it turned light or dark.
pub var changed: *const fn () void = loop.nothing;

pub fn now() *const Theme {
    return if (is_dark) &dark else &light;
}

/// Takes this theme, with these in place of its own primary and secondary colour.
pub fn use(name: config.Theme, primary: ?Color, secondary: ?Color) void {
    const pair = pairOf(name);
    dark = with(pair.dark, primary, secondary, pair.dark.raised, true);
    light = with(pair.light, primary, secondary, pair.light.surface, false);
}

/// Makes them readable. `under` is the background they stand out from the least.
fn with(plain: Theme, primary: ?Color, secondary: ?Color, under: Color, to_white: bool) Theme {
    var t = plain;
    if (primary) |col| {
        t.primary = tint.readable(col, under, 4.5, to_white);
        t.on_primary = tint.ink(t.primary);
    }
    if (secondary) |col| t.secondary = tint.readable(col, under, 4.5, to_white);
    return t;
}

const SPACE: [*:0]const u8 = "org.freedesktop.appearance";
const KEY: [*:0]const u8 = "color-scheme";

/// Reads the system's setting, and follows it from now on. Needs `dbus.start`.
pub fn start() void {
    const b = dbus.session orelse return;
    _ = dbus.sd_bus_add_match(b, null, "type='signal',interface='org.freedesktop.portal.Settings',member='SettingChanged',arg0='org.freedesktop.appearance'", onChange, null);
    _ = dbus.sd_bus_call_method_async(b, null, "org.freedesktop.portal.Desktop", "/org/freedesktop/portal/desktop", "org.freedesktop.portal.Settings", "ReadOne", onAnswer, null, "ss", SPACE, KEY);
}

fn onAnswer(m: *dbus.Message, _: ?*anyopaque, _: ?*dbus.Error) callconv(.c) c_int {
    follow(m);
    return 1;
}

fn onChange(m: *dbus.Message, _: ?*anyopaque, _: ?*dbus.Error) callconv(.c) c_int {
    var space: [*:0]const u8 = "";
    var key: [*:0]const u8 = "";
    if (dbus.sd_bus_message_read(m, "ss", &space, &key) > 0 and std.mem.eql(u8, std.mem.span(key), std.mem.span(KEY))) follow(m);
    return 0;
}

/// Turns the whole system dark or light.
pub fn set(dark_now: bool) void {
    job.launch(&.{ "gsettings", "set", "org.gnome.desktop.interface", "color-scheme", if (dark_now) "prefer-dark" else "prefer-light" });
    is_dark = dark_now;
    changed();
}

/// 1 asks for dark, 2 for light, 0 doesn't mind.
fn follow(m: *dbus.Message) void {
    const to_dark = (dbus.variant(m, i32) orelse return) != 2;
    if (to_dark == is_dark) return;
    is_dark = to_dark;
    changed();
}

test "every theme is readable, with its own colours and with any others" {
    defer use(.sky_ember, null, null);

    for (std.enums.values(config.Theme)) |name| {
        for ([_]?Color{ null, .hex(0xffd400), .hex(0x8b0000), .hex(0x000000), .hex(0xffffff), .hex(0x6b21a8), .hex(0x00ff00) }) |own| {
            use(name, own, own);
            for ([_]Theme{ dark, light }) |t| {
                for ([_]Color{ t.surface, t.raised }) |under| {
                    for ([_]Color{ t.primary, t.secondary, t.on, t.muted, t.red, t.green }) |col| {
                        try std.testing.expect(tint.contrast(col, under) >= 4.5);
                    }
                }
                try std.testing.expect(tint.contrast(t.primary, t.on_primary) >= 4.5);
            }
        }
    }
}

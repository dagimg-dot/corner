//! The shell: starts the services, says who is told when something changes, and
//! runs the loop.
const std = @import("std");
const platform = @import("platform");
const globals = platform.globals;
const loop = platform.loop;
const dbus = platform.dbus;
const config = platform.config;
const draw = @import("draw");
const custom = draw.custom;
const text = draw.text;
const theme = draw.theme;
const pics = draw.pics;
const services = @import("services");
const clock = services.clock;
const machine = services.machine;
const niri = services.niri;
const mpris = services.mpris;
const volume = services.volume;
const network = services.network;
const bluetooth = services.bluetooth;
const audio = services.audio;
const messages = services.messages;
const upower = services.upower;
const tray = services.tray;
const backlight = services.backlight;
const cards = @import("messages/cards.zig");
const bar = @import("bar.zig");
const osd = @import("osd.zig");
const panels = @import("panels.zig");
const apps = @import("panels/tray.zig");
const power = @import("power.zig");
const popups = @import("messages/popups.zig");
const wallpaper = @import("wallpaper.zig");
const curtain = @import("curtain.zig");
const share = @import("share.zig");
pub const remote = @import("remote.zig");

test {
    _ = &run; // reaches every file, and with that every test
}

pub fn run() !void {
    text.fonts = try .init(std.heap.c_allocator);
    platform.state.load();
    _ = config.load();
    useColors();
    draw.input.start();
    globals.output_ready = outputReady;
    globals.output_gone = outputGone;

    // What is on screen follows what the services say.
    for ([_]*(*const fn () void){
        &clock.changed,   &machine.changed,  &niri.changed,      &mpris.changed,
        &network.changed, &messages.changed, &bluetooth.changed, &upower.changed,
    }) |hook| hook.* = redraw;
    theme.changed = themeChanged;
    audio.changed = panels.draw;
    volume.changed = volumeChanged;
    tray.changed = trayChanged;
    backlight.changed = osd.light;
    pics.changed = picturesChanged;
    messages.gone = cards.forget;
    config.changed = configChanged;
    config.icons_changed = custom.readIcons;
    custom.changed = customChanged;

    try clock.start();
    try machine.start();
    try services.activity.start();
    try niri.start();
    try volume.start();
    try network.start();
    try dbus.start();
    theme.start();
    mpris.start();
    messages.start();
    remote.start();
    tray.start();
    services.night.start();
    services.sleep.start();
    bluetooth.start();
    upower.start();
    try bar.start();
    try popups.start();
    try panels.start();
    try osd.start();
    try curtain.start();
    config.follow() catch |err| std.log.warn("changed settings need a restart: {t}", .{err});
    custom.apply();
    custom.readIcons();
    backlight.start() catch |err| std.log.warn("brightness: {t}", .{err});
    osd.light(); // from here on, only a change shows

    try globals.connect();
    welcome(); // needs a screen
    share.update();
    try loop.run();
}

fn redraw() void {
    bar.draw();
    panels.draw();
    popups.draw();
}

fn themeChanged() void {
    redraw();
    wallpaper.recolor();
}

/// Once, to someone new: what to do about the empty screen.
fn welcome() void {
    if (platform.state.get("wallpaper") != null or platform.state.get("welcomed") != null) return;
    _ = messages.tell(null, "Corner is running", "To choose a wallpaper, run: corner wallpaper FILE", false) catch return;
    platform.state.set("welcomed", "yes");
}

/// The message about a mistake in the settings, while there is one.
var mistake: ?u32 = null;

fn tellMistake() void {
    const title, const why = if (config.problem) |why|
        .{ "Your settings weren't applied", why }
    else if (custom.font_problem) |why|
        .{ "Your font wasn't applied", why }
    else if (custom.icon_problem) |why|
        .{ "One of your icons wasn't applied", why }
    else {
        if (mistake) |id| if (messages.byId(id)) |m| messages.remove(m);
        mistake = null;
        return;
    };
    mistake = messages.tell(mistake, title, why, true) catch null;
}

fn configChanged() void {
    if (config.problem == null) {
        useColors();
        custom.apply();
        themeChanged();
        apps.update();
        share.update();
    }
    tellMistake();
}

/// Another font or other icons.
fn customChanged() void {
    picturesChanged(); // sizes are different too
    popups.draw();
    if (config.problem == null) tellMistake(); // that one has been told
}

fn useColors() void {
    const of = struct {
        fn of(str: ?[]const u8) ?draw.canvas.Color {
            return .hex(config.color(str orelse return null).?); // checked when it was read
        }
    }.of;
    theme.use(config.now.theme, of(config.now.primary), of(config.now.secondary));
}

fn picturesChanged() void {
    popups.picturesChanged();
    panels.draw();
    trayChanged(null); // draws the bar too
}

/// Null when it could be any app. Most aren't in the bar.
fn trayChanged(app: ?*const tray.Item) void {
    if (app == null or app == apps.pinned()) bar.draw();
    apps.update();
}

fn volumeChanged() void {
    redraw();
    osd.sound();
}

fn outputReady(o: *globals.Output) void {
    curtain.ensure(o);
    wallpaper.ensure(o);
    bar.ensure(o);
}

fn outputGone(o: *globals.Output) void {
    panels.forget(o);
    popups.forget(o);
    osd.forget(o);
    power.forget(o);
    curtain.forget(o);
    wallpaper.remove(o);
    bar.remove(o);
}

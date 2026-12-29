//! The power menu: lock, sleep, log out, restart, shut down. Clicked, or
//! picked with 1 to 5.
const std = @import("std");
const wl = @import("platform").wl;
const globals = @import("platform").globals;
const surface = @import("draw").surface;
const Surface = surface.Surface;
const Pen = surface.Pen;
const Key = @import("platform").keyboard.Key;
const Icon = @import("draw").text.Icon;
const Spring = @import("draw").spring.Spring;
const theme = @import("draw").theme;
const controls = @import("ui").controls;
const job = @import("platform").job;
const curtain = @import("curtain.zig");

const Action = struct {
    icon: Icon,
    name: []const u8,
    run: []const []const u8,
    /// It ends the session.
    last: bool = false,
};

/// Our own program, wherever it's installed.
const SELF = "/proc/self/exe";

const actions = [_]Action{
    .{ .icon = .lock, .name = "Lock", .run = &.{ SELF, "lock" } },
    .{ .icon = .moon, .name = "Sleep", .run = &.{ SELF, "sleep" } },
    // Through niri: ending the session through logind breaks the login screen.
    .{ .icon = .logout, .name = "Log out", .run = &.{ "niri", "msg", "action", "quit", "--skip-confirmation" }, .last = true },
    .{ .icon = .restart, .name = "Restart", .run = &.{ "systemctl", "reboot" }, .last = true },
    .{ .icon = .power, .name = "Shut down", .run = &.{ "systemctl", "poweroff" }, .last = true },
};

const SIDE: f32 = 112;
const GAP: f32 = 8;
const PAD: f32 = 12;
const AROUND = controls.AROUND;
const W = AROUND * 2 + PAD * 2 + SIDE * actions.len + GAP * (actions.len - 1);
const H = AROUND * 2 + PAD * 2 + SIDE;

const view: surface.View = .{ .paint = paint, .step = step, .key = key, .unfocused = gone, .closed = gone };

var on: Surface = undefined;
var is_open = false;
var shown: Spring = undefined;

pub fn open(o: *globals.Output) void {
    if (is_open) return;
    on.init(&view, .{
        .name = "corner-power",
        .output = o,
        .layer = .overlay,
        .anchor = 0,
        .w = @intFromFloat(W),
        .h = @intFromFloat(H),
        .zone = -1,
        .keyboard = .on_click,
    }) catch |err| return std.log.err("power menu: {t}", .{err});
    on.setInput(.{ .x = AROUND, .y = AROUND, .w = W - 2 * AROUND, .h = H - 2 * AROUND });
    is_open = true;
    shown = .amount;
    shown.target = 1;
}

pub fn close() void {
    if (!is_open) return;
    is_open = false;
    on.deinit();
}

/// Its output went away.
pub fn forget(o: *globals.Output) void {
    if (is_open and on.output == o) close();
}

fn gone(_: *Surface) void {
    close();
}

fn step(_: *Surface, dt: f32) bool {
    return shown.step(dt);
}

fn paint(_: *Surface, p: Pen) void {
    const t = theme.now();
    p.cv.fade = shown.x;
    const box = p.at(AROUND, AROUND * (2 - shown.x));
    controls.sheet(box, .{ .x = 0, .y = 0, .w = W - 2 * AROUND, .h = H - 2 * AROUND });

    for (actions, 0..) |a, i| {
        const b = box.at(PAD + @as(f32, @floatFromInt(i)) * (SIDE + GAP), PAD);
        const r: @import("draw").canvas.Rect = .{ .x = 0, .y = 0, .w = SIDE, .h = SIDE };
        const lit = b.hit(r, .{ .click = pick, .arg = i });
        const ink = if (lit) t.on_primary else t.on;
        b.box(r, 5, if (lit) t.primary else t.raised);
        b.icon(a.icon, 26, SIDE / 2, SIDE / 2 - 14, ink);
        b.writeMid(.medium, 13.5, SIDE / 2, SIDE / 2 + 20, a.name, ink);
        b.writeEnd(.medium, 12, SIDE - 12, 16, &.{'1' + @as(u8, @intCast(i))}, ink.alpha(0.65));
    }
}

fn key(_: *Surface, k: Key) void {
    switch (k) {
        .escape => close(),
        .text => |s| if (s.len == 1 and s[0] >= '1' and s[0] < '1' + actions.len) pick(s[0] - '1'),
        else => {},
    }
}

fn pick(i: usize) void {
    close();
    if (actions[i].last) curtain.close(actions[i].run) else job.launch(actions[i].run);
}

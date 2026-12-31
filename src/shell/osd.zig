//! The popup at the bottom of the screen when the volume or the brightness
//! changes. It takes no clicks and leaves by itself.
const std = @import("std");
const c = @import("platform").c;
const wl = @import("platform").wl;
const globals = @import("platform").globals;
const loop = @import("platform").loop;
const surface = @import("draw").surface;
const Surface = surface.Surface;
const canvas = @import("draw").canvas;
const Pen = surface.Pen;
const Icon = @import("draw").text.Icon;
const Spring = @import("draw").spring.Spring;
const theme = @import("draw").theme;
const controls = @import("ui").controls;
const volume = @import("services").volume;
const machine = @import("services").machine;
const panels = @import("panels.zig");
const niri = @import("services").niri;

const STAY_MS = 1400;
/// By then it has faded out.
const FADE_MS = 400;

const W: f32 = 248;
const H: f32 = 48;
const AROUND = controls.AROUND;
const BOTTOM = 44;

const view: surface.View = .{ .paint = paint, .step = step, .closed = closed };

var on: Surface = undefined;
var is_open = false;
var hide_at: i64 = 0;
var shown: Spring = undefined;

const Level = struct { percent: u8, muted: bool = false };
const What = enum { sound, light };

var levels: std.EnumArray(What, ?Level) = .initFill(null);
var what: What = .sound;
/// The output that level is of.
var output: ?u32 = null;

pub fn start() !void {
    try loop.beforeSleep(tick);
}

/// Shows the volume, when it's another than last time.
pub fn sound() void {
    const v = volume.state;

    // Another output has a level of its own, so nobody changed it. At login the
    // headphones come first, and then the speakers take over.
    const now = if (v.ready) v.output else null;
    if (now != output) levels.set(.sound, null);
    output = now;

    if (v.ready) told(.sound, .{ .percent = percent(v.level), .muted = v.muted });
}

/// The same for the brightness.
pub fn light() void {
    told(.light, .{ .percent = percent(machine.brightness() orelse return) });
}

fn percent(level: f32) u8 {
    return @intFromFloat(@round(std.math.clamp(level, 0, 2) * 100));
}

fn told(which: What, level: Level) void {
    const before = levels.get(which);
    levels.set(which, level);
    if (before == null or std.meta.eql(before.?, level)) return; // the first is how it was

    what = which;
    if (panels.showsLevels()) return;
    show(globals.outputNamed(niri.focusedOutput()) orelse return) catch |err| std.log.err("volume popup: {t}", .{err});
}

fn show(o: *globals.Output) !void {
    if (is_open and on.output != o) close();
    if (!is_open) {
        try on.init(&view, .{
            .name = "corner-osd",
            .output = o,
            .layer = .overlay,
            .anchor = wl.ANCHOR_BOTTOM,
            .w = @intFromFloat(W + 2 * AROUND),
            .h = @intFromFloat(H + 2 * AROUND),
            .margin = .{ 0, 0, @intFromFloat(BOTTOM - AROUND), 0 },
            .zone = -1,
        });
        on.setInput(.{ .x = 0, .y = 0, .w = 0, .h = 0 });
        is_open = true;
        shown = .amount;
    }
    shown.target = 1;
    hide_at = c.monoMs() + STAY_MS;
    on.draw();
}

fn close() void {
    is_open = false;
    on.deinit();
}

/// Its output went away.
pub fn forget(o: *globals.Output) void {
    if (is_open and on.output == o) close();
}

fn closed(_: *Surface) void {
    close();
}

fn tick(ms: i64) i64 {
    if (!is_open) return loop.NEVER;
    if (ms < hide_at) return hide_at - ms;
    if (ms >= hide_at + FADE_MS) {
        close();
        return loop.NEVER;
    }

    if (shown.target != 0) {
        shown.target = 0;
        on.draw();
    }
    return hide_at + FADE_MS - ms;
}

fn step(_: *Surface, dt: f32) bool {
    return shown.step(dt);
}

fn paint(_: *Surface, p: Pen) void {
    const t = theme.now();
    const level = levels.get(what) orelse return;
    const share = @min(@as(f32, @floatFromInt(level.percent)) / 100, 1);

    p.cv.fade = shown.x;
    const b = p.at(AROUND, AROUND * (2 - shown.x));
    controls.sheet(b, .{ .x = 0, .y = 0, .w = W, .h = H });

    const icon: Icon = switch (what) {
        .light => .sun,
        .sound => if (level.muted) .volume_off else if (share < 0.01) .volume_none else if (share < 0.5) .volume_low else .volume,
    };
    b.icon(icon, 20, b.iconFrom(icon, 20, 16), H / 2, if (level.muted) t.muted else t.on);

    const bar: canvas.Rect = .{ .x = 52, .y = H / 2 - 3, .w = W - 52 - 16 - b.width(.text, 13, "100") - 16, .h = 6 };
    b.box(bar, 3, t.raised);
    if (share > 0) b.box(.{ .x = bar.x, .y = bar.y, .w = @max(bar.w * share, 6), .h = 6 }, 3, if (level.muted) t.muted else t.primary);

    var buf: [8]u8 = undefined;
    b.writeEnd(.text, 13, W - 16, H / 2, std.fmt.bufPrint(&buf, "{d}", .{level.percent}) catch "", if (level.muted) t.muted else t.on);
}

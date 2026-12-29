//! What is playing: cover, title, position and the three main controls.
const std = @import("std");
const surface = @import("draw").surface;
const Pen = surface.Pen;
const Rect = surface.Rect;
const controls = @import("ui").controls;
const theme = @import("draw").theme;
const pics = @import("draw").pics;
const mpris = @import("services").mpris;
const panels = @import("../panels.zig");

const WIDTH: f32 = 292;
const EMPTY: f32 = 120;

// The record: its cover, and around it the ring that says how far it is.
const COVER: f32 = 164;
const RING: f32 = 4;
const AROUND: f32 = 8;
const WHOLE: f32 = COVER + 2 * (AROUND + RING);
const TOP: f32 = 8;
const NAMES: f32 = TOP + WHOLE + 24;
const BUTTONS: f32 = NAMES + 24 + 40;
const HEIGHT: f32 = BUTTONS + 20;

pub const panel: panels.Panel = .{ .w = WIDTH, .most = HEIGHT, .height = height, .paint = paint, .closed = closed, .second = panels.draw };

var cover: pics.Held = .{};
/// Where the ring is being dragged to, from 0 to 1.
var seeking: ?f32 = null;

fn closed() void {
    cover.forget();
    seeking = null;
}

fn playing() ?*mpris.Player {
    const player = mpris.current() orelse return null;
    return if (player.status == .stopped) null else player;
}

fn height() f32 {
    return if (playing() == null) EMPTY else HEIGHT;
}

fn paint(p: Pen) void {
    const t = theme.now();
    const player = playing() orelse return p.writeMid(.text, 14, WIDTH / 2, EMPTY / 2, "Nothing is playing", t.muted);

    const mid = WIDTH / 2;
    const cy = TOP + WHOLE / 2;
    const disc: Rect = .{ .x = mid - COVER / 2, .y = cy - COVER / 2, .w = COVER, .h = COVER };
    if (cover.follow(player.art.text(), @intFromFloat(@round(COVER * p.s)))) |pic| p.image(pic, disc, COVER / 2) else {
        p.box(disc, COVER / 2, t.raised);
        p.icon(.music, 44, mid, cy, t.muted);
    }

    const radius = (WHOLE - RING) / 2;
    p.ring(mid, cy, radius, RING, 1, t.hover);
    // Live streams have no length, so there's nothing to seek in.
    if (player.length_us > 0) {
        const length: f32 = @floatFromInt(@divFloor(player.length_us, 1000));
        const at = seeking orelse player.share();
        const r: Rect = .{ .x = mid - WHOLE / 2 - 8, .y = cy - WHOLE / 2 - 8, .w = WHOLE + 16, .h = WHOLE + 16 };
        const over = p.hit(r, .{ .slide = seek, .ring = COVER / 2 });
        p.ring(mid, cy, radius, RING, at, t.primary);
        if (over or seeking != null) {
            const turn = at * std.math.tau;
            p.box(.{ .x = mid + radius * @sin(turn) - 7, .y = cy - radius * @cos(turn) - 7, .w = 14, .h = 14 }, 7, t.primary);
        }

        var buf: [16]u8 = undefined;
        _ = p.write(.text, 12, 0, BUTTONS, time(at * length / 1000, &buf), t.muted);
        p.writeEnd(.text, 12, WIDTH, BUTTONS, time(length / 1000, &buf), t.muted);
    }

    p.writeMidFit(.semibold, 16, mid, NAMES, WIDTH, player.title.text(), t.on);
    p.writeMidFit(.text, 13, mid, NAMES + 24, WIDTH, player.artist.text(), t.muted);

    controls.iconButton(p, .previous, 20, 40, mid - 52, BUTTONS, t.on, controls.previous, 0);
    controls.iconButton(p, if (player.status == .playing) .pause else .play, 28, 48, mid, BUTTONS, t.on, controls.playPause, 0);
    controls.iconButton(p, .next, 20, 40, mid + 52, BUTTONS, t.on, controls.next, 0);
}

/// "3:07" or "1:02:03".
fn time(seconds: f32, buf: []u8) []const u8 {
    const s: u32 = @intFromFloat(@max(seconds, 0));
    if (s >= 3600) return std.fmt.bufPrint(buf, "{d}:{d:0>2}:{d:0>2}", .{ s / 3600, s % 3600 / 60, s % 60 }) catch "";
    return std.fmt.bufPrint(buf, "{d}:{d:0>2}", .{ s / 60, s % 60 }) catch "";
}

fn seek(_: usize, to: f32, done: bool) void {
    seeking = if (done) null else to;
    if (done) if (playing()) |player| mpris.seek(player, @intFromFloat(@as(f64, to) * @as(f64, @floatFromInt(player.length_us))));
    panels.draw();
}

test "times" {
    var buf: [16]u8 = undefined;
    try std.testing.expectEqualStrings("3:07", time(187.9, &buf));
    try std.testing.expectEqualStrings("1:02:03", time(3723, &buf));
}

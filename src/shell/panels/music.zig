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
const COVER: f32 = 172;
const NAMES: f32 = COVER + 12;
const SEEK: f32 = NAMES + 50;
const EMPTY: f32 = 120;

pub const panel: panels.Panel = .{ .w = WIDTH, .most = SEEK + 48 + 56, .height = height, .paint = paint, .closed = closed, .second = panels.draw };

var cover: ?*pics.Pic = null;
/// The address `cover` came from.
var cover_of: [512]u8 = undefined;
var cover_len: usize = 0;
/// Where the slider is being dragged to, from 0 to 1.
var seeking: ?f32 = null;

fn closed() void {
    pics.drop(cover);
    cover = null;
    cover_len = 0;
    seeking = null;
}

fn playing() ?*mpris.Player {
    const player = mpris.current() orelse return null;
    return if (player.status == .stopped) null else player;
}

fn height() f32 {
    const player = playing() orelse return EMPTY;
    // Live streams have no length, so there's nothing to seek in.
    return SEEK + 56 + @as(f32, if (player.length_us > 0) 48 else 0);
}

fn loadCover(art: []const u8, scale: f32) void {
    if (std.mem.eql(u8, cover_of[0..cover_len], art)) return;
    pics.drop(cover);
    cover_len = @min(art.len, cover_of.len);
    @memcpy(cover_of[0..cover_len], art[0..cover_len]);
    cover = if (art.len == 0) null else pics.get(&.{art}, @intFromFloat(@round(WIDTH * scale)), @intFromFloat(@round(COVER * scale)), .cover);
}

fn paint(p: Pen) void {
    const t = theme.now();
    const player = playing() orelse return p.writeMid(.text, 14, WIDTH / 2, EMPTY / 2, "Nothing is playing", t.muted);

    loadCover(player.art.text(), p.s);
    const square: Rect = .{ .x = 0, .y = 0, .w = WIDTH, .h = COVER };
    if (if (cover) |pic| pic.picture() else null) |pic| p.image(pic, square, 5) else {
        p.box(square, 5, t.raised);
        p.icon(.music, 40, WIDTH / 2, COVER / 2, t.muted);
    }

    _ = p.writeFit(.semibold, 17, 8, NAMES + 10, WIDTH - 16, player.title.text(), t.on);
    _ = p.writeFit(.text, 14, 8, NAMES + 32, WIDTH - 16, player.artist.text(), t.muted);

    var y = SEEK;
    if (player.length_us > 0) {
        const length: f32 = @floatFromInt(@divFloor(player.length_us, 1000));
        const at = seeking orelse @as(f32, @floatFromInt(@divFloor(player.positionUs(), 1000))) / length;
        controls.slider(p, 8, y + 12, WIDTH - 16, at, seek, 0);

        var buf: [16]u8 = undefined;
        _ = p.write(.text, 12, 8, y + 34, time(at * length / 1000, &buf), t.muted);
        p.writeEnd(.text, 12, WIDTH - 8, y + 34, time(length / 1000, &buf), t.muted);
        y += 48;
    }

    const mid = WIDTH / 2;
    const cy = y + 30;
    controls.iconButton(p, .previous, 18, 36, mid - 56, cy, t.on, controls.previous, 0);
    controls.iconButton(p, .next, 18, 36, mid + 56, cy, t.on, controls.next, 0);
    const main: Rect = .{ .x = mid - 24, .y = cy - 24, .w = 48, .h = 48 };
    const over = p.hit(main, .{ .click = controls.playPause });
    p.box(main, 5, if (over) t.primary.mix(t.on, 0.15) else t.primary);
    p.icon(if (player.status == .playing) .pause else .play, 22, mid, cy, t.on_primary);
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

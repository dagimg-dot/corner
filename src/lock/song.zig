//! What's playing, on a card of glass above the photo: the cover and title, how
//! far the song is, and the controls.
const std = @import("std");
const canvas = @import("draw").canvas;
const text = @import("draw").text;
const surface = @import("draw").surface;
const loop = @import("platform").loop;
const mpris = @import("services").mpris;
const pics = @import("draw").pics;
const part = @import("part.zig");
const Base = part.Base;
const Part = part.Part;
const Surface = surface.Surface;
const Pen = surface.Pen;

const gpa = std.heap.c_allocator;
const white: canvas.Color = .hex(0xffffff);

pub const Song = struct {
    piece: Part,
    sheet: part.Pane,
    cover: ?*pics.Pic = null,
    /// Which picture `cover` is.
    art: [512]u8 = undefined,
    art_len: usize = 0,
    /// The second of the song that's on the card.
    second: i64 = -1,

    const W = 290 + 2 * part.PANE_PAD;
    const H = 132 + 2 * part.PANE_PAD;
    const COVER = 40;
    /// Where the card ends; the photo begins at 738.
    const BOTTOM = 712;
    const BOX: canvas.Rect = .{ .x = part.PANE_PAD, .y = part.PANE_PAD, .w = W - 2 * part.PANE_PAD, .h = H - 2 * part.PANE_PAD };

    pub fn create(base: *Base) !*Song {
        const m = try gpa.create(Song);
        errdefer gpa.destroy(m);
        try m.piece.create(base, &song_view, .{ .x = -W / 2, .y = BOTTOM + part.PANE_PAD - H, .w = W, .h = H });
        errdefer m.piece.destroy();
        m.* = .{ .piece = m.piece, .sheet = undefined };
        m.sheet = try m.piece.pane(BOX, 8);

        // Smoked, so that white words read on a bright wallpaper too.
        const u = base.unit() * base.root.scale();
        var cv = canvas.Canvas.init(m.sheet.px, m.sheet.w, m.sheet.h);
        cv.roundRect(.{ .x = BOX.x * u, .y = BOX.y * u, .w = BOX.w * u, .h = BOX.h * u }, @splat(8 * u), canvas.Color.hex(0x05070d).alpha(0.42));

        m.piece.show();
        m.update();
        return m;
    }

    pub fn destroy(m: *Song) void {
        pics.drop(m.cover);
        gpa.free(m.sheet.px);
        m.piece.destroy();
        gpa.destroy(m);
    }

    /// Shows what's playing now, and asks for its cover if that's another one.
    pub fn update(m: *Song) void {
        const art = if (mpris.current()) |p| p.art.text() else "";
        if (!std.mem.eql(u8, art, m.art[0..m.art_len])) {
            @memcpy(m.art[0..art.len], art);
            m.art_len = art.len;
            pics.drop(m.cover);
            const side: usize = @intFromFloat(@round(COVER * m.piece.base.unit() * m.piece.on.scale()));
            m.cover = if (art.len > 0) pics.get(&.{art}, side, side, .cover) else null;
        }
        m.piece.on.draw();
    }

    /// Moves the time on. Returns in how many ms the next second starts.
    pub fn tick(m: *Song) i64 {
        const p = mpris.current() orelse return loop.NEVER;
        const second = seconds(p.positionUs());
        if (second != m.second) m.piece.on.draw();
        m.second = second;
        return untilNext(p.positionUs(), p.length_us, p.status == .playing);
    }
};

fn seconds(us: i64) i64 {
    return @divFloor(@max(us, 0), std.time.us_per_s);
}

fn untilNext(at: i64, length: i64, playing: bool) i64 {
    if (!playing or at >= length) return loop.NEVER;
    return @divFloor(std.time.us_per_s - @mod(at, std.time.us_per_s), std.time.us_per_ms) + 1;
}

/// 1:04, or 1:02:09 for long ones.
fn time(buf: []u8, s: i64) []const u8 {
    const v: u64 = @intCast(s);
    return (if (v >= 3600)
        std.fmt.bufPrint(buf, "{d}:{d:0>2}:{d:0>2}", .{ v / 3600, v / 60 % 60, v % 60 })
    else
        std.fmt.bufPrint(buf, "{d}:{d:0>2}", .{ v / 60, v % 60 })) catch "";
}

const song_view: surface.View = .{ .paint = paintSong, .closed = part.never };

fn paintSong(on: *Surface, view_pen: Pen) void {
    const m: *Song = @fieldParentPtr("piece", @as(*Part, @fieldParentPtr("on", on)));
    const player = mpris.current() orelse return;
    const pen = part.layout(view_pen, m.piece.base);
    const b = Song.BOX;
    const mid = b.x + b.w / 2;
    const left = b.x + 14;
    const right = b.x + b.w - 14;

    // The glass fills the piece and nothing is under it: copying is enough.
    const wide = @min(m.sheet.w, pen.cv.w);
    for (0..@min(m.sheet.h, pen.cv.h)) |y| @memcpy(pen.cv.px[y * pen.cv.w ..][0..wide], m.sheet.px[y * m.sheet.w ..][0..wide]);

    // Radio has no end, so no bar: the other two rows share its room.
    const timed = player.length_us > 0;
    const top: f32 = b.y + if (timed) @as(f32, 34) else 42;
    const bottom: f32 = b.y + if (timed) @as(f32, 107) else 98;

    const cover: canvas.Rect = .{ .x = left, .y = top - Song.COVER / 2, .w = Song.COVER, .h = Song.COVER };
    if (if (m.cover) |p| p.picture() else null) |p| pen.image(p, cover, 5) else {
        pen.box(cover, 5, white.alpha(0.18));
        pen.icon(.music, 20, cover.x + cover.w / 2, top, white);
    }
    const words = cover.x + cover.w + 12;
    _ = pen.writeFit(.semibold, 13, words, top - 9, right - words, player.title.text(), white);
    _ = pen.writeFit(.medium, 12, words, top + 9, right - words, player.artist.text(), white.alpha(0.75));

    if (timed) {
        const y = b.y + 73;
        const at = player.positionUs();
        const gone = seconds(at);
        var buf: [24]u8 = undefined;
        _ = pen.write(.medium, 11, left, y, time(&buf, gone), white.alpha(0.75));
        buf[0] = '-';
        const rest = time(buf[1..], seconds(player.length_us) - @min(gone, seconds(player.length_us)));
        pen.writeEnd(.medium, 11, right, y, buf[0 .. rest.len + 1], white.alpha(0.75));

        const side: f32 = if (player.length_us >= 3600 * std.time.us_per_s) 54 else 38;
        const track: canvas.Rect = .{ .x = left + side, .y = y - 2.5, .w = right - left - 2 * side, .h = 5 };
        const share: f32 = @floatCast(@as(f64, @floatFromInt(at)) / @as(f64, @floatFromInt(player.length_us)));
        pen.box(track, 2.5, white.alpha(0.25));
        pen.box(.{ .x = track.x, .y = track.y, .w = @max(track.w * std.math.clamp(share, 0, 1), track.h), .h = track.h }, 2.5, white);
    }

    const playing = player.status == .playing;
    const buttons = [_]struct { text.Icon, [*:0]const u8 }{ .{ .previous, "Previous" }, .{ if (playing) .pause else .play, "PlayPause" }, .{ .next, "Next" } };
    for (buttons, [_]f32{ -58, 0, 58 }) |button, dx| {
        const r: canvas.Rect = .{ .x = mid + dx - 18, .y = bottom - 17, .w = 36, .h = 34 };
        if (part.hit(view_pen, m.piece.base, r, .{ .click = pressed, .arg = @intFromPtr(button[1]) })) pen.box(r, 5, white.alpha(0.2));
        pen.icon(button[0], if (dx == 0) 26 else 22, mid + dx, bottom, white);
    }
}

fn pressed(arg: usize) void {
    mpris.command(@ptrFromInt(arg));
}

test "the time counts by the second, and stops with the song" {
    var buf: [24]u8 = undefined;
    try std.testing.expectEqualStrings("1:04", time(&buf, 64));
    try std.testing.expectEqualStrings("1:02:09", time(&buf, 3729));

    try std.testing.expectEqual(501, untilNext(1_500_000, 9_000_000, true));
    try std.testing.expectEqual(1001, untilNext(2_000_000, 9_000_000, true));
    try std.testing.expectEqual(loop.NEVER, untilNext(1_500_000, 9_000_000, false));
    try std.testing.expectEqual(loop.NEVER, untilNext(9_000_000, 9_000_000, true));
    try std.testing.expectEqual(loop.NEVER, untilNext(5_000_000, 0, true)); // radio
}

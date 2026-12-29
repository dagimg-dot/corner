//! One message, drawn the same way as a pop-up and in the list: app and time on
//! top, then the message, in the colour of the app's icon.
const std = @import("std");
const canvas = @import("draw").canvas;
const surface = @import("draw").surface;
const Pen = surface.Pen;
const Rect = surface.Rect;
const text = @import("draw").text;
const theme = @import("draw").theme;
const tint = @import("draw").tint;
const pics = @import("draw").pics;
const messages = @import("services").messages;
const Message = messages.Message;
const mpris = @import("services").mpris;
const controls = @import("controls.zig");

const gpa = std.heap.c_allocator;

const PADDING: f32 = 14;
const GAP: f32 = 9;
const HEADER: f32 = 22;
const ICON: f32 = 22;
const PICTURE: f32 = 56;
const BUTTON: f32 = 32;
const STRIP: f32 = 3;

const TITLE: f32 = 15;
const TITLE_LINE: f32 = 19;
const BODY: f32 = 13.5;
const BODY_LINE: f32 = 18;
const BETWEEN: f32 = 3;

// ---- the pictures of a message ----

const Look = struct {
    m: *Message,
    icon: ?*pics.Pic,
    picture: ?*pics.Pic,
};

var looks: std.ArrayList(Look) = .empty;

/// `scale` is the buffer pixels in a point.
fn look(m: *Message, scale: f32) *const Look {
    for (looks.items) |*l| if (l.m == m) return l;

    const icon: usize = @intFromFloat(@round(ICON * scale));
    const big: usize = @intFromFloat(@round(PICTURE * scale));
    looks.append(gpa, .{
        .m = m,
        .icon = if (m.icons.len > 0) pics.get(m.icons, icon, icon, .contain) else null,
        .picture = if (m.drawn) |d| own(d) else if (m.picture.len > 0) pics.get(&.{m.picture}, big, big, .cover) else null,
    }) catch @panic("out of memory");
    return &looks.items[looks.items.len - 1];
}

fn own(d: messages.Drawn) ?*pics.Pic {
    const px = gpa.dupe(u32, d.px) catch return null;
    return pics.own(px, d.w, d.h) catch {
        gpa.free(px);
        return null;
    };
}

/// Lets go of a message's pictures. For `messages.gone`.
pub fn forget(m: *Message) void {
    for (looks.items, 0..) |l, i| if (l.m == m) {
        pics.drop(l.icon);
        pics.drop(l.picture);
        _ = looks.swapRemove(i);
        return;
    };
}

/// Whether its icon is there, or known to be missing: until then its colour
/// isn't known either.
pub fn ready(m: *Message, scale: f32) bool {
    const icon = look(m, scale).icon orelse return true;
    return icon.state != .loading;
}

// ---- drawing ----

pub const Options = struct {
    w: f32,
    /// In the list instead of on its own.
    raised: bool = false,
    time: []const u8,
    /// How much of the countdown is left, from 0 to 1.
    left: ?f32 = null,
    /// Called with the message's id.
    open: *const fn (usize) void,
    close: *const fn (usize) void,
};

/// The words of a card, broken into lines for a width.
const Words = struct {
    title_buf: [2][]const u8,
    body_buf: [4][]const u8,
    title: usize,
    body: usize,
    h: f32,
    wide: f32,

    fn of(m: *Message, w: f32, scale: f32) Words {
        var o: Words = undefined;
        const l = look(m, scale);
        const has_picture = if (l.picture) |p| p.state != .missing else false;
        o.wide = w - 2 * PADDING - if (has_picture) PICTURE + 12 else 0;
        o.title = text.fonts.wrap(.semibold, TITLE * scale, m.title, o.wide * scale, &o.title_buf).len;
        o.body = text.fonts.wrap(.text, BODY * scale, m.body, o.wide * scale, &o.body_buf).len;

        o.h = lines(o.title, TITLE_LINE) + lines(m.earlier.len, BODY_LINE + BETWEEN) + lines(o.body, BODY_LINE) + if (o.body > 0) BETWEEN else 0;
        if (has_picture) o.h = @max(o.h, PICTURE);
        return o;
    }

    fn lines(n: usize, each: f32) f32 {
        return @as(f32, @floatFromInt(n)) * each;
    }
};

pub fn height(m: *Message, w: f32, scale: f32, strip: bool) f32 {
    return 2 * PADDING + HEADER + GAP + Words.of(m, w, scale).h +
        (if (m.music or m.actions.len > 0) GAP + BUTTON else 0) + (if (strip) GAP + STRIP else 0);
}

/// Draws the card from the pen on, `h` tall as `height` said.
pub fn draw(p: Pen, m: *Message, h: f32, o: Options) void {
    const l = look(m, p.s);
    const icon: ?canvas.Picture = if (l.icon) |i| i.picture() else null;
    const base: canvas.Color = if (m.critical) .hex(0xff7869) else (if (icon) |i| tint.main(i) else null) orelse theme.now().primary;
    const c = tint.on(if (o.raised) theme.now().raised else theme.now().surface, base);
    const words: Words = .of(m, o.w, p.s);
    const id: usize = m.id;

    const card: Rect = .{ .x = 0, .y = 0, .w = o.w, .h = h };
    p.box(card, if (o.raised) 6 else 8, c.fill);
    _ = p.hit(card, .{ .click = o.open, .arg = id });

    drawHeader(p, m, icon, c, o);

    // The message, with the earlier ones of the same person above it.
    var y = PADDING + HEADER + GAP;
    if (l.picture) |pic| if (pic.picture()) |px| p.image(px, .{ .x = o.w - PADDING - PICTURE, .y = y, .w = PICTURE, .h = PICTURE }, 6);
    const below = y + words.h;
    for (words.title_buf[0..words.title]) |line| {
        _ = p.writeFit(.semibold, TITLE, PADDING, y + TITLE_LINE / 2, words.wide, line, c.text);
        y += TITLE_LINE;
    }
    for (m.earlier) |line| {
        y += BETWEEN;
        _ = p.writeFit(.text, BODY, PADDING, y + BODY_LINE / 2, words.wide, line[0 .. std.mem.indexOfScalar(u8, line, '\n') orelse line.len], c.faint);
        y += BODY_LINE;
    }
    y += BETWEEN;
    for (words.body_buf[0..words.body]) |line| {
        _ = p.writeFit(.text, BODY, PADDING, y + BODY_LINE / 2, words.wide, line, if (m.earlier.len > 0) c.text else c.soft);
        y += BODY_LINE;
    }
    y = below + GAP;

    if (m.music) {
        const playing = if (mpris.current()) |q| q.status == .playing and messages.names(m, q) else false;
        var x = PADDING;
        for ([_]text.Icon{ .previous, if (playing) .pause else .play, .next }, [_]*const fn (usize) void{ controls.previous, controls.playPause, controls.next }, 0..) |which, click, i| {
            const r: Rect = .{ .x = x, .y = y, .w = 34, .h = BUTTON };
            drawButton(p, r, i == 1, c, click, id);
            p.icon(which, 16, r.x + r.w / 2, r.y + r.h / 2, if (i == 1) c.on_accent else c.text);
            x += r.w + 6;
        }
        y += BUTTON + GAP;
    } else if (m.actions.len > 0) {
        // No wider than an even share, so that all of them fit.
        const n: f32 = @floatFromInt(m.actions.len);
        const share = (o.w - 2 * PADDING - 6 * (n - 1)) / n;
        var x = PADDING;
        for (m.actions, 0..) |a, i| {
            const r: Rect = .{ .x = x, .y = y, .w = @min(p.width(.semibold, 13, a.label) + 28, share), .h = BUTTON };
            drawButton(p, r, i == 0, c, choose, id * 4 + i);
            var buf: [128]u8 = undefined;
            const label = text.fonts.fit(.semibold, 13 * p.s, a.label, (r.w - 16) * p.s, &buf);
            p.writeMid(.semibold, 13, r.x + r.w / 2, r.y + r.h / 2, label, if (i == 0) c.on_accent else c.text);
            x += r.w + 6;
        }
        y += BUTTON + GAP;
    }

    if (o.left) |left| {
        const w = o.w - 2 * PADDING;
        p.box(.{ .x = PADDING, .y = y, .w = w, .h = STRIP }, 1.5, c.quiet);
        if (left > 0) p.box(.{ .x = PADDING, .y = y, .w = @max(w * left, STRIP), .h = STRIP }, 1.5, c.accent);
    }
}

fn drawHeader(p: Pen, m: *Message, icon: ?canvas.Picture, c: tint.Tint, o: Options) void {
    const cy = PADDING + HEADER / 2;
    const square: Rect = .{ .x = PADDING, .y = PADDING, .w = ICON, .h = ICON };
    if (icon) |i| p.image(i, square, 5) else {
        p.box(square, 5, c.accent);
        p.icon(if (m.critical) .alert else switch (m.kind) {
            .music => .music,
            .photo => .photo,
            .battery => .battery,
            .download => .download,
            .chat => .message,
            .terminal => .terminal,
            .other => .bell,
        }, 14, PADDING + ICON / 2, cy, c.on_accent);
    }

    const right = o.w - PADDING - HEADER;
    const close: Rect = .{ .x = right, .y = PADDING, .w = HEADER, .h = HEADER };
    if (p.hit(close, .{ .click = o.close, .arg = m.id })) p.box(close, 5, c.quiet);
    p.icon(.x, 14, right + HEADER / 2, cy, c.text);
    p.writeEnd(.text, 12, right - 8, cy, o.time, c.soft);

    const x = p.writeFit(.semibold, 12.5, PADDING + ICON + 8, cy, 190, if (m.app.len > 0) m.app else "Message", c.accent);
    if (m.count > 1) {
        var buf: [24]u8 = undefined;
        _ = p.write(.text, 12.5, x + 8, cy, std.fmt.bufPrint(&buf, "{d} messages", .{m.count}) catch "", c.soft);
    }
}

fn drawButton(p: Pen, r: Rect, main: bool, c: tint.Tint, click: *const fn (usize) void, arg: usize) void {
    const over = p.hit(r, .{ .click = click, .arg = arg });
    const fill = if (main) c.accent else c.quiet;
    p.box(r, 5, if (over) fill.mix(c.text, 0.15) else fill);
}

// ---- clicks ----

/// `arg` is the message's id times four, plus which action.
fn choose(arg: usize) void {
    const m = messages.byId(arg / 4) orelse return;
    // It may have been updated since this button was drawn.
    if (arg % 4 < m.actions.len) messages.act(m, m.actions[arg % 4]);
}

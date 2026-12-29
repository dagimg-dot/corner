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
const logo = @import("ui").logo;
const clock = @import("services").clock;
const Spring = @import("draw").spring.Spring;

const gpa = std.heap.c_allocator;

pub const PADDING: f32 = 12;
const GAP: f32 = 8;
const HEADER: f32 = 22;
const ICON: f32 = 22;
const PICTURE: f32 = 56;
const BUTTON: f32 = 32;
const STRIP: f32 = 3;

/// In a stack, each card further back is this much narrower on each side.
const INSET: f32 = 10;
/// And shows this much of itself below the one before it.
const PEEK: f32 = 7;

/// The app, the count and the time: one size, so that they stand on one line.
const LABEL: f32 = 12.5;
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
    words: Words = undefined,
    /// The width, scale and picture `words` were broken into lines for, kept
    /// because a list that moves asks for them every frame.
    broken: [3]f32 = @splat(0),
};

var looks: std.ArrayList(Look) = .empty;

/// `scale` is the buffer pixels in a point.
fn look(m: *Message, scale: f32) *Look {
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

/// Breaks the lines anew: another font, or other icons.
pub fn reflow() void {
    for (looks.items) |*l| l.broken = @splat(0);
}

/// Whether its icon is there, or known to be missing: until then its colour
/// isn't known either.
pub fn ready(m: *Message, scale: f32) bool {
    const icon = look(m, scale).icon orelse return true;
    return icon.state != .loading;
}

// ---- stacks ----

/// Whether two messages lie in one stack. Critical ones are never covered.
pub fn together(a: *const Message, b: *const Message) bool {
    return !a.critical and !b.critical and std.mem.eql(u8, a.app, b.app);
}

/// How far below the front of its stack the card `at` places back starts. No
/// more than two show.
pub fn peek(at: usize) f32 {
    return PEEK * @as(f32, @floatFromInt(@min(at, 2)));
}

// ---- drawing ----

/// How the x of a card comes and goes with the pointer: quickly.
pub const appear: Spring = .{ .x = 0, .target = 0, .pull = 900, .brake = 60, .near = 0.01 };

pub const Options = struct {
    /// Only what it says, without the card itself.
    bare: bool = false,
    w: f32,
    /// In the list instead of on its own.
    raised: bool = false,
    /// How long ago it came, as `when` says it.
    time: []const u8,
    /// How much of its x shows, from 0 to 1: it's there for the pointer.
    x: f32,
    /// How much of the countdown is left, from 0 to 1.
    left: ?f32 = null,
    /// How far back in a stack: 0 in front, 1 and 2 peek out below it, 3 is out
    /// of sight.
    depth: f32 = 0,
    /// The messages in the whole stack, said on the card in front instead of its
    /// own as far as the stack is `closed` (0 to 1).
    total: u32 = 0,
    closed: f32 = 0,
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
        const l = look(m, scale);
        const has_picture = if (l.picture) |p| p.state != .missing else false;
        const asked: [3]f32 = .{ w, scale, @floatFromInt(@intFromBool(has_picture)) };
        if (std.mem.eql(f32, &l.broken, &asked)) return l.words;

        const o = &l.words;
        o.wide = w - 2 * PADDING - if (has_picture) PICTURE + 12 else 0;
        o.title = text.fonts.wrap(.semibold, TITLE * scale, m.title, o.wide * scale, &o.title_buf).len;
        o.body = text.fonts.wrap(.text, BODY * scale, m.body, o.wide * scale, &o.body_buf).len;
        o.h = lines(o.title, TITLE_LINE) + lines(m.earlier.len, BODY_LINE + BETWEEN) + lines(o.body, BODY_LINE) + if (o.body > 0) BETWEEN else 0;
        if (has_picture) o.h = @max(o.h, PICTURE);
        l.broken = asked;
        return o.*;
    }

    fn lines(n: usize, each: f32) f32 {
        return @as(f32, @floatFromInt(n)) * each;
    }
};

pub fn height(m: *Message, w: f32, scale: f32, strip: bool) f32 {
    return 2 * PADDING + HEADER + GAP + Words.of(m, w, scale).h +
        (if (m.music or m.actions.len > 0) GAP + BUTTON else 0) + (if (strip) GAP + STRIP else 0);
}

/// Where the card itself is, from the pen: narrower the further back it lies.
pub fn shape(w: f32, h: f32, depth: f32) Rect {
    const side = INSET * std.math.clamp(depth, 0, 2);
    return .{ .x = side, .y = 0, .w = w - 2 * side, .h = h };
}

/// Whether the pointer is anywhere on the card at the pen, on a button or not.
pub fn pointed(p: Pen, w: f32, h: f32) bool {
    const at = p.on.pointer orelse return false;
    const b = p.px(shape(w, h, 0));
    const x = at[0] * p.s;
    const y = at[1] * p.s;
    return x >= @max(b.x, p.cv.clip[0]) and x < @min(b.x + b.w, p.cv.clip[2]) and y >= @max(b.y, p.cv.clip[1]) and y < @min(b.y + b.h, p.cv.clip[3]);
}

/// "5m", "9:05 AM" or "Dec 28"; nothing in the first minute.
pub fn when(at: i64, now: i64, buf: []u8) []const u8 {
    if (now - at < 60) return "";
    if (now - at < 3600) return std.fmt.bufPrint(buf, "{d}m", .{@divFloor(now - at, 60)}) catch "";
    const then: clock.Clock = .at(at);
    return if (then.day() == clock.Clock.at(now).day()) then.time(buf) else then.format("%b %-d", buf);
}

/// Draws the card from the pen on, `h` tall as `height` said.
pub fn draw(p: Pen, m: *Message, h: f32, o: Options) void {
    if (o.depth >= 3) return;
    const faded = p.cv.fade;
    defer p.cv.fade = faded;
    p.cv.fade *= @min(3 - o.depth, 1);

    const l = look(m, p.s);
    const icon: ?canvas.Picture = if (l.icon) |i| i.picture() else null;
    const c = colors(m, icon, o.raised);
    const id: usize = m.id;

    // Further back it's dimmer too. On a light theme a card is as light as what
    // is behind it, so there dimmer is towards the colour of the text.
    const card = shape(o.w, h, o.depth);
    const back = std.math.clamp(o.depth, 0, 2);
    if (!o.bare) p.box(card, if (o.raised) 6 else 8, if (theme.is_dark) c.fill.mix(theme.now().surface, 0.14 * back) else c.fill.mix(theme.now().on, 0.06 * back));
    _ = p.hit(card, .{ .click = o.open, .arg = id });

    // Only a card in front says anything, and nothing of it hangs out of the card.
    const said = 1 - 1.5 * o.depth;
    if (said <= 0) return;
    p.cv.fade *= @min(said, 1);
    const before = p.clip(card);
    defer p.unclip(before);

    const words: Words = .of(m, o.w, p.s);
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
        for ([_]text.Icon{ .previous, if (playing) .pause else .play, .next }, [_]*const fn (usize) void{ mpris.previous, mpris.playPause, mpris.next }, 0..) |which, click, i| {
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

fn colors(m: *const Message, icon: ?canvas.Picture, raised: bool) tint.Tint {
    const base: canvas.Color = if (m.critical) .hex(0xff7869) else (if (icon) |i| tint.main(i) else null) orelse theme.now().primary;
    return tint.on(if (raised) theme.now().raised else theme.now().surface, base);
}

/// What a card in the list is filled with.
pub fn background(m: *Message, scale: f32) canvas.Color {
    return colors(m, if (look(m, scale).icon) |i| i.picture() else null, true).fill;
}

fn drawHeader(p: Pen, m: *Message, icon: ?canvas.Picture, c: tint.Tint, o: Options) void {
    const cy = PADDING + HEADER / 2;
    const square: Rect = .{ .x = PADDING, .y = PADDING, .w = ICON, .h = ICON };
    if (icon) |i| p.image(i, square, 5) else if (m.own) logo.draw(p, .here, PADDING, PADDING + 1, ICON - 2, 0, c.text, c.accent, c.fill) else {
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

    const faded = p.cv.fade;
    defer p.cv.fade = faded;

    // At the right only the x, while the pointer is on the card.
    const right = o.w - PADDING - HEADER;
    const close: Rect = .{ .x = right, .y = PADDING, .w = HEADER, .h = HEADER };
    const over = p.hit(close, .{ .click = o.close, .arg = m.id });
    if (o.x > 0) {
        p.cv.fade = faded * @min(o.x, 1);
        p.box(close, 5, if (over) c.quiet.mix(c.text, 0.15) else c.quiet);
        p.icon(.x, 14, right + HEADER / 2, cy, c.text);
        p.cv.fade = faded;
    }

    // After the name the count and then the time: "Chat  4 messages · 2m". The
    // stack's count and the card's own fade into each other as it opens.
    const closed = if (o.total > 1) std.math.clamp(o.closed, 0, 1) else 0;
    var bufs: [2][24]u8 = undefined;
    var counts: [2][]const u8 = .{ "", "" };
    var widest: f32 = 0;
    for (&counts, &bufs, [_]u32{ o.total, m.count }) |*words, *buf, count| {
        if (count < 2) continue;
        words.* = std.fmt.bufPrint(buf, "{d} messages", .{count}) catch "";
        widest = @max(widest, p.width(.text, LABEL, words.*) + 8);
    }

    // The longest time always has its room, so a name isn't cut anew when one turns up.
    const start = PADDING + ICON + 8;
    const room = right - 8 - start - widest - p.width(.text, LABEL, " · 00:00 AM");
    const x = p.writeFit(.semibold, LABEL, start, cy, room, name(m.app), c.accent) + 8;

    var time_at = x;
    for (counts, [_]f32{ closed, 1 - closed }) |words, part| {
        if (words.len == 0 or part == 0) continue;
        p.cv.fade = faded * part;
        const end = p.write(.text, LABEL, x, cy, words, c.soft);
        const next = if (o.time.len > 0) p.write(.text, LABEL, end, cy, " · ", c.faint) else end;
        time_at += (next - x) * part;
    }
    p.cv.fade = faded;
    _ = p.write(.text, LABEL, time_at, cy, o.time, c.faint);
}

/// What an app is called when it didn't say.
pub fn name(app: []const u8) []const u8 {
    return if (app.len > 0) app else "Message";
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

test "how long ago" {
    var buf: [24]u8 = undefined;
    const now = 1798545600; // around noon in any time zone near Europe and Africa
    try std.testing.expectEqualStrings("", when(now - 59, now, &buf));
    try std.testing.expectEqualStrings("1m", when(now - 60, now, &buf));
    try std.testing.expectEqualStrings("59m", when(now - 3599, now, &buf));
    try std.testing.expect(std.mem.indexOfScalar(u8, when(now - 3600, now, &buf), ':') != null);
    try std.testing.expectEqualStrings("Dec 2", when(now - 2 * 86400, now, &buf)[0..5]);
}

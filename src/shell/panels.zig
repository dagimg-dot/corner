//! What hangs under the bar: one box. It fades in under the piece that opened
//! it, glides on when another piece is clicked, and closes with Esc or a click
//! anywhere else.
const std = @import("std");
const c = @import("platform").c;
const wl = @import("platform").wl;
const globals = @import("platform").globals;
const loop = @import("platform").loop;
const surface = @import("draw").surface;
const Surface = surface.Surface;
const Pen = surface.Pen;
const Rect = surface.Rect;
const Spring = @import("draw").spring.Spring;
const Key = @import("platform").keyboard.Key;
const theme = @import("draw").theme;
const bar = @import("bar.zig");

/// Wi-Fi, Bluetooth, sound and battery are the quick panel with that card open;
/// pinned is the menu of the app that has its own place in the bar.
pub const Kind = enum { calendar, music, quick, wifi, bluetooth, sound, battery, notes, system, tray, pinned };

pub fn isQuick(kind: Kind) bool {
    return switch (kind) {
        .quick, .wifi, .bluetooth, .sound, .battery => true,
        else => false,
    };
}

/// What one panel does. All sizes are in points, without the padding.
pub const Panel = struct {
    /// The widest it gets.
    w: f32,
    /// The tallest it gets.
    most: f32,
    height: *const fn () f32,
    /// How wide it is now, when that isn't always `w`.
    narrow: ?*const fn () f32 = null,
    pad: f32 = PADDING,
    /// False while it can't say its size yet.
    ready: *const fn () bool = always,
    paint: *const fn (Pen) void,
    /// Moves its own parts; true while they're on their way.
    step: *const fn (f32) bool = still,
    /// Its height moves by itself, so the panel follows at once.
    grows: bool = false,
    opened: *const fn (Kind) void = ignore,
    /// It was open already, as another kind.
    turned: *const fn (Kind) void = ignore,
    closed: *const fn () void = loop.nothing,
    scroll: *const fn (f32) void = ignoreScroll,
    /// Returns whether it used the key.
    key: *const fn (Key) bool = ignoreKey,
    /// Called every second while it's open.
    second: *const fn () void = loop.nothing,

    fn width(p: *const Panel) f32 {
        return if (p.narrow) |f| f() else p.w;
    }

    fn always() bool {
        return true;
    }
    fn still(_: f32) bool {
        return false;
    }
    fn ignore(_: Kind) void {}
    fn ignoreScroll(_: f32) void {}
    fn ignoreKey(_: Key) bool {
        return false;
    }
};

fn panelOf(kind: Kind) *const Panel {
    return switch (kind) {
        .calendar => &@import("panels/calendar.zig").panel,
        .music => &@import("panels/music.zig").panel,
        .quick, .wifi, .bluetooth, .sound, .battery => &@import("panels/quick/quick.zig").panel,
        .notes => &@import("messages/list.zig").panel,
        .system => &@import("panels/system.zig").panel,
        .tray, .pinned => &@import("panels/tray.zig").panel,
    };
}

pub const PADDING: f32 = 12;
const RADIUS: f32 = 8;
/// Between the bar and the panel.
pub const DROP: f32 = 6;
/// Room around it, should a glide run a little past its end.
const AROUND: f32 = 8;
/// It comes down this far while it fades in.
const SLIDE: f32 = 10;

/// The box. Opening something else while it's there moves and reshapes it.
const Open = struct {
    kind: Kind,
    panel: *const Panel,
    /// What was in it before, while that fades out.
    from: ?*const Panel = null,
    /// 0 shows `from`, 1 the panel.
    mix: Spring = .amount,
    shown: Spring = .amount,
    left: Spring = glide,
    wide: Spring = glide,
    tall: Spring = glide,
    /// It has a place and a size.
    placed: bool = false,
    /// Still on its way from another panel.
    turning: bool = false,
    closing: bool = false,
    /// The middle of what it hangs under, and the width of the screen.
    middle: f32,
    screen: f32,
    second: i64,

    const glide: Spring = .{ .x = 0, .target = 0, .pull = 289, .brake = 34, .near = 0.3 };
};

/// Also there while it fades out.
var now: ?Open = null;

/// The compositor gives the keyboard only to a surface that is new, so each
/// panel gets one. The one before stays until the new one has drawn the same.
var surfaces: [2]Surface = undefined;
/// Where the left edge of each is, on the screen.
var origin: [2]f32 = undefined;
var front: u1 = 0;
var behind = false;

const view: surface.View = .{ .paint = paint, .step = step, .scroll = scroll, .key = key, .unfocused = unfocused, .closed = gone };

pub fn start() !void {
    try loop.beforeSleep(tick);
}

/// For a click on the bar: the same piece closes what it opened. `under` is the
/// middle of the piece that was clicked, null for a keyboard shortcut.
pub fn toggle(kind: Kind, output: *globals.Output, under: ?f32) void {
    // One that is fading out was open a moment ago: the click itself closed it.
    // The quick panel's button also closes it with a card open.
    if (now) |*n| if ((n.kind == kind or (kind == .quick and isQuick(n.kind))) and surfaces[front].output == output) return close();
    open(kind, output, under);
}

fn open(kind: Kind, output: *globals.Output, under: ?f32) void {
    if (now != null and surfaces[front].output != output) destroy();
    const screen = bar.widthOn(output) orelse return;
    const middle = under orelse bar.middleOf(kind, output) orelse bar.middleOf(.quick, output) orelse screen / 2;
    const panel = panelOf(kind);

    // Wide enough for the whole way there.
    const w = panel.w + 2 * panel.pad;
    var from = place(middle, w, screen);
    var to = from + w;
    var tall = panel.most + 2 * panel.pad;
    if (now) |*n| if (n.placed) {
        from = @min(from, n.left.x);
        to = @max(to, n.left.x + n.wide.x);
        tall = @max(tall, n.tall.x);
    };
    if (!newSurface(output, @floor(from), @ceil(to), tall)) return destroy();

    if (now) |*n| {
        n.kind = kind;
        n.middle = middle;
        n.closing = false;
        n.turning = true;
        if (n.panel == panel) return panel.turned(kind);

        // It fades on from how visible it is: it may still be coming itself.
        n.mix.jump(mixFor(if (n.from == null) 1 else coming(n.mix.x)));
        leave(n);
        n.from = n.panel;
        n.panel = panel;
    } else now = .{ .kind = kind, .panel = panel, .middle = middle, .screen = screen, .second = @divFloor(c.monoMs(), 1000) };
    panel.opened(kind);
}

fn newSurface(output: *globals.Output, from: f32, to: f32, tall: f32) bool {
    if (behind) surfaces[front].deinit() else if (now != null) {
        // It stands still from here on: `now` is about the new one.
        surfaces[front].moving = false;
        surfaces[front].dirty = false;

        front = 1 - front;
        behind = true;
    }

    const s = &surfaces[front];
    s.init(&view, .{
        .name = "corner-panel",
        .output = output,
        .anchor = wl.ANCHOR_TOP | wl.ANCHOR_LEFT,
        .w = @intFromFloat(to - from + 2 * AROUND),
        .h = @intFromFloat(@ceil(DROP + tall + AROUND)),
        .margin = .{ 0, 0, 0, @intFromFloat(from - AROUND) },
        .keyboard = .on_click,
    }) catch |err| {
        std.log.err("can't open a panel: {t}", .{err});
        if (behind) front = 1 - front;
        behind = false;
        return false;
    };
    if (behind) s.scale120 = surfaces[1 - front].scale120;
    origin[front] = from - AROUND;
    return true;
}

/// Where the left edge goes of something `w` wide under `middle`.
fn place(middle: f32, w: f32, screen: f32) f32 {
    return @round(std.math.clamp(middle - w / 2, bar.GAP, @max(screen - bar.GAP - w, bar.GAP)));
}

/// What is open turned into another kind by itself, for the next click on the bar.
pub fn became(kind: Kind) void {
    if (now) |*n| n.kind = kind;
}

pub fn close() void {
    const n = &(now orelse return);
    n.closing = true;
    n.shown.target = 0;
    draw();
}

/// Draws the open panel again, for when what it shows changed.
pub fn draw() void {
    if (now != null) surfaces[front].draw();
}

/// The screen it is on.
pub fn where() ?*globals.Output {
    return if (now != null) surfaces[front].output else null;
}

/// Whether this is what it shows, and not on its way out.
pub fn shows(panel: *const Panel) bool {
    return if (now) |*n| n.panel == panel and !n.closing else false;
}

/// The volume and brightness are on the screen already.
pub fn showsLevels() bool {
    const n = &(now orelse return false);
    return !n.closing and isQuick(n.kind);
}

pub fn scale() f32 {
    return if (now != null) surfaces[front].scale() else 1;
}

/// Its output went away.
pub fn forget(output: *globals.Output) void {
    if (where() == output) destroy();
}

/// What faded out is done.
fn leave(n: *Open) void {
    const p = n.from orelse return;
    n.from = null;
    p.closed();
}

fn destroy() void {
    const n = &(now orelse return);
    leave(n);
    n.panel.closed();
    if (behind) surfaces[1 - front].deinit();
    behind = false;
    surfaces[front].deinit();
    now = null;
}

fn gone(_: *Surface) void {
    destroy();
}

fn unfocused(s: *Surface) void {
    if (s == &surfaces[front]) close();
}

fn tick(ms: i64) i64 {
    const n = &(now orelse return loop.NEVER);
    if (behind and surfaces[front].w > 0) {
        surfaces[1 - front].deinit();
        behind = false;
    }
    if (n.mix.x == 1) leave(n);
    if (n.closing and (n.shown.x == 0 or surfaces[front].w == 0)) {
        destroy();
        return loop.NEVER;
    }

    const second = @divFloor(ms, 1000);
    if (second != n.second) {
        n.second = second;
        n.panel.second();
    }
    return 1000 - @mod(ms, 1000);
}

fn scroll(_: *Surface, amount: f32) void {
    const n = &now.?;
    n.panel.scroll(amount);
    draw();
}

fn key(_: *Surface, k: Key) void {
    const n = &now.?;
    if (n.panel.key(k)) return draw();
    if (k == .escape) close();
}

fn step(s: *Surface, dt: f32) bool {
    if (s != &surfaces[front]) return false; // the one it left stands still
    const n = &now.?;
    var moving = n.panel.step(dt);
    for ([_]*Spring{ &n.shown, &n.mix, &n.left, &n.wide, &n.tall }) |v| if (v.step(dt)) {
        moving = true;
    };
    if (!n.mix.moving() and !n.left.moving() and !n.wide.moving() and !n.tall.moving()) n.turning = false;
    return moving;
}

/// Says where the box has to go for what's in it now.
fn aim(n: *Open) void {
    const w = n.panel.width() + 2 * n.panel.pad;
    n.wide.target = w;
    n.left.target = place(n.middle, w, n.screen);
    n.tall.target = @min(n.panel.height(), n.panel.most) + 2 * n.panel.pad;
    if (!n.placed) for ([_]*Spring{ &n.left, &n.wide, &n.tall }) |v| v.jump(v.target);
    if (n.panel.grows and !n.turning) n.tall.jump(n.tall.target);
    n.placed = true;
    n.mix.target = 1;
    if (!n.closing) n.shown.target = 1;
}

/// How visible the two are at `mix`: one is nearly gone before the other comes.
pub fn going(mix: f32) f32 {
    return std.math.clamp(1 - 2.5 * mix, 0, 1);
}

pub fn coming(mix: f32) f32 {
    return std.math.clamp((mix - 0.25) / 0.75, 0, 1);
}

/// Where what is `visible` now starts to go.
pub fn mixFor(visible: f32) f32 {
    return (1 - visible) / 2.5;
}

fn paint(s: *Surface, p: Pen) void {
    const n = &now.?;
    if (n.panel.ready()) aim(n);
    if (!n.placed) return s.setInput(.{ .x = 0, .y = 0, .w = 0, .h = 0 });

    const k = std.math.clamp(n.shown.x, 0, 1);
    const r: Rect = .{ .x = n.left.x - origin[front], .y = DROP - (1 - k) * SLIDE, .w = n.wide.x, .h = n.tall.x };
    p.cv.fade = k;
    p.box(r, RADIUS, theme.now().surface);

    const before = p.clip(r);
    if (n.from) |old| {
        p.cv.fade = k * going(n.mix.x);
        if (p.cv.fade > 0) old.paint(p.at(r.x + old.pad, r.y + old.pad));
        s.area_count = 0; // it takes no clicks any more
    }
    p.cv.fade = if (n.from == null) k else k * coming(n.mix.x);
    n.panel.paint(p.at(r.x + n.panel.pad, r.y + n.panel.pad));
    p.unclip(before);
    s.setInput(r);
}

test "a panel that is left while it fades in fades out from there" {
    for ([_]f32{ 0, 0.3, 1 }) |v| try std.testing.expectApproxEqAbs(v, going(mixFor(v)), 0.001);
    try std.testing.expectEqual(@as(f32, 1), coming(1));
}

test "the bin closes the panel once the cards are in it, and new messages pop up again" {
    const messages = @import("services").messages;
    const text = @import("draw").text;
    const Canvas = @import("draw").canvas.Canvas;
    const gpa = std.testing.allocator;
    text.fonts = try .init(std.heap.c_allocator);
    messages.gone = @import("messages/cards.zig").forget;

    const list = panelOf(.notes);
    const s = &surfaces[front];
    s.* = .{ .view = &view, .output = undefined, .proxy = undefined, .viewport = @ptrFromInt(8), .scale120 = 120 };
    now = .{ .kind = .notes, .panel = list, .middle = 0, .screen = 0, .second = 0 };
    defer now = null;
    list.opened(.notes);
    defer list.closed();
    _ = try messages.tell(null, "Hello", "", false);

    const w: usize = @intFromFloat(list.w);
    const h: usize = @intFromFloat(list.most);
    const px = try gpa.alloc(u32, w * h);
    defer gpa.free(px);
    @memset(px, 0);
    var cv: Canvas = .init(px, w, h);
    const p: Pen = .{ .cv = &cv, .s = 1, .on = s };

    list.paint(p);
    try std.testing.expect(messages.reading);
    s.pointer = .{ list.w - 8, 12 };
    s.button(false, true);
    try std.testing.expectEqual(0, messages.list.items.len);
    try std.testing.expect(!now.?.closing); // the card is still on its way

    for (0..100) |_| {
        list.paint(p);
        _ = list.step(0.01);
    }
    try std.testing.expect(now.?.closing);
    try std.testing.expect(!messages.reading);
}

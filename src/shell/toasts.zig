//! The messages that pop up at the top right: they spring in, make room for
//! each other, show how long they stay, and slide away.
const std = @import("std");
const libc = @import("platform").c;
const wl = @import("platform").wl;
const globals = @import("platform").globals;
const loop = @import("platform").loop;
const job = @import("platform").job;
const niri = @import("services").niri;
const messages = @import("services").messages;
const Message = messages.Message;
const surface = @import("draw").surface;
const Surface = surface.Surface;
const Pen = surface.Pen;
const Spring = @import("draw").spring.Spring;
const cards = @import("ui").cards;
const bar = @import("bar.zig");

const gpa = std.heap.c_allocator;

const WIDTH: f32 = 396;
const GAP: f32 = 8;
const DROP: f32 = 6;
/// Around the cards, for their shadow and the bounce.
const AROUND: f32 = 26;

const ON_SCREEN = 4;
const SHOW_MS = 6000;
/// When there are buttons to choose from.
const READ_MS = 10000;
const MOST_MS = 15000;
const FOREVER = std.math.maxInt(i32);
/// The countdown strip moves too slowly to need every frame.
const STRIP_MS = 66;

const LEAVE: f32 = 0.17;
const COME: f32 = 72;

const bouncy: Spring = .{ .x = 0, .target = 0, .pull = 221, .brake = 22 };

const Card = struct {
    m: *Message,
    y: Spring = bouncy,
    shift: Spring = bouncy,
    age: f32 = 0,
    /// Seconds since it started to go.
    leaving: ?f32 = null,
    left: i64,
    total: i64,
};

/// Top first.
var shown: std.ArrayList(Card) = .empty;
/// Not yet on screen: their icon is still being read.
var waiting: std.ArrayList(*Message) = .empty;

var on: Surface = undefined;
var is_open = false;
var height: u32 = 0;
var watch: Stopwatch = .{};
var last_sound: i64 = 0;
var last_strip: i64 = 0;

const view: surface.View = .{ .paint = paint, .step = step, .closed = closed };

pub fn start() !void {
    messages.arrived = arrived;
    messages.removed = removed;
    try loop.beforeSleep(tick);
}

pub fn draw() void {
    if (is_open) on.draw();
}

/// Its output went away.
pub fn forget(o: *globals.Output) void {
    if (is_open and on.output == o) closed(&on);
}

fn closed(_: *Surface) void {
    for (shown.items) |c| messages.drop(c.m);
    shown.clearRetainingCapacity();
    close();
}

fn close() void {
    is_open = false;
    on.deinit();
}

// ---- what comes and goes ----

fn arrived(m: *Message, before: ?*Message) void {
    if (messages.reading or (messages.quiet and !m.critical)) return;
    if (!m.silent and libc.monoMs() - last_sound > 500) { // one sound for a whole burst
        last_sound = libc.monoMs();
        job.launch(&.{ "pw-play", "/usr/share/sounds/freedesktop/stereo/message.oga" });
    }

    const o = output() orelse return;
    if (!cards.ready(m, if (is_open) on.scale() else bar.scaleOf(o))) {
        waiting.append(gpa, m) catch {};
        return;
    }
    show(m, before, o) catch |err| std.log.err("can't show a message: {t}", .{err});
}

/// A picture was read. For `pics.changed`.
pub fn picturesChanged() void {
    var i: usize = 0;
    while (i < waiting.items.len) {
        const m = waiting.items[i];
        const o = output() orelse return;
        if (cards.ready(m, bar.scaleOf(o))) {
            _ = waiting.orderedRemove(i);
            show(m, null, o) catch |err| std.log.err("can't show a message: {t}", .{err});
        } else i += 1;
    }
    if (is_open) place(); // one without its picture is lower
}

fn output() ?*globals.Output {
    return globals.outputNamed(niri.focusedOutput());
}

fn show(m: *Message, before: ?*Message, o: *globals.Output) !void {
    if (!is_open) {
        height = @intFromFloat(AROUND);
        try on.init(&view, .{
            .name = "corner-messages",
            .output = o,
            .layer = .overlay,
            .anchor = wl.ANCHOR_TOP | wl.ANCHOR_RIGHT,
            .w = @intFromFloat(WIDTH + 2 * AROUND),
            .h = height,
            .margin = .{ 0, bar.GAP - @as(i32, @intFromFloat(AROUND)), 0, 0 },
        });
        is_open = true;
    }

    const time = timeFor(m);
    messages.hold(m);

    // The next message of the same person takes the place of the card before it.
    if (before) |b| for (shown.items) |*c| if (c.m == b and c.leaving == null) {
        messages.drop(b);
        c.m = m;
        c.left = time;
        c.total = time;
        return place();
    };

    var card: Card = .{ .m = m, .left = time, .total = time };
    card.shift.x = COME;
    shown.insert(gpa, 0, card) catch |err| {
        messages.drop(m);
        return err;
    };

    var n: usize = 0;
    for (shown.items) |*c| {
        if (c.leaving != null) continue;
        n += 1;
        if (n > ON_SCREEN) c.leaving = 0;
    }
    place();
}

/// How long a message stays, in ms.
fn timeFor(m: *const Message) i64 {
    if (m.critical or m.timeout == 0) return FOREVER;
    const usual: i64 = if (m.actions.len > 0 or m.music) READ_MS else SHOW_MS;
    return if (m.timeout > 0) std.math.clamp(m.timeout, usual, MOST_MS) else usual;
}

fn removed(m: *Message) void {
    for (waiting.items, 0..) |w, i| if (w == m) {
        _ = waiting.orderedRemove(i);
        break;
    };
    for (shown.items) |*c| if (c.m == m and c.leaving == null) {
        c.leaving = 0;
    };
    draw();
}

/// Only takes it off the screen: it stays in the list.
fn hide(id: usize) void {
    for (shown.items) |*c| if (c.m.id == id and c.leaving == null) {
        c.leaving = 0;
    };
    draw();
}

/// The list is open: everything is in there.
pub fn hideAll() void {
    waiting.clearRetainingCapacity();
    for (shown.items) |*c| if (c.leaving == null) {
        c.leaving = 0;
    };
    draw();
}

fn openIt(id: usize) void {
    if (messages.byId(id)) |m| messages.open(m);
}

// ---- time ----

/// Counts only the time in which it runs: not before the first card, and not
/// while someone reads one.
const Stopwatch = struct {
    at: i64 = 0,
    running: bool = false,

    /// The ms since the last lap. `run` says whether the next lap counts.
    fn lap(self: *Stopwatch, ms: i64, run: bool) i64 {
        const passed = if (self.running) ms - self.at else 0;
        self.* = .{ .at = ms, .running = run };
        return passed;
    }
};

fn counting() bool {
    // Someone reading a card needs all of them to stay.
    if (!is_open or on.pointer != null) return false;
    return for (shown.items) |*c| {
        if (c.leaving == null and c.total != FOREVER) break true;
    } else false;
}

fn tick(ms: i64) i64 {
    const passed = watch.lap(ms, counting());
    if (!is_open) return loop.NEVER;
    if (shown.items.len == 0) {
        close();
        return loop.NEVER;
    }

    if (!watch.running) return loop.NEVER;

    var changed = false;
    for (shown.items) |*c| {
        if (c.leaving != null or c.total == FOREVER) continue;
        c.left -= passed;
        if (c.left <= 0) {
            c.leaving = 0;
            changed = true;
        }
    }

    if (changed or ms - last_strip >= STRIP_MS) {
        last_strip = ms;
        on.draw();
    }
    return @max(last_strip + STRIP_MS - ms, 1);
}

// ---- drawing ----

/// Tells every card where it belongs, and makes room for them.
fn place() void {
    var y: f32 = 0;
    for (shown.items) |*c| {
        c.y.target = y;
        if (c.age == 0) c.y.jump(y);
        y += heightOf(c) + GAP;
    }

    fitHeight();
    on.draw();
}

/// As tall as the cards need, where they are now and where they're going.
fn fitHeight() void {
    var bottom: f32 = 0;
    for (shown.items) |*c| bottom = @max(bottom, @max(c.y.x, c.y.target) + heightOf(c));

    const want: u32 = @intFromFloat(@ceil(DROP + bottom + AROUND));
    if (want == height) return;
    height = want;
    on.resize(@intFromFloat(WIDTH + 2 * AROUND), want);
}

fn heightOf(c: *const Card) f32 {
    return cards.height(c.m, WIDTH, on.scale(), c.total != FOREVER);
}

fn step(_: *Surface, dt: f32) bool {
    var moving = false;
    var gone = false;
    var i = shown.items.len;
    while (i > 0) {
        i -= 1;
        const c = &shown.items[i];
        c.age += dt;
        if (c.y.step(dt)) moving = true;
        if (c.shift.step(dt)) moving = true;
        if (c.leaving) |*t| {
            t.* += dt;
            moving = true;
            if (t.* >= LEAVE) {
                messages.drop(c.m);
                _ = shown.orderedRemove(i);
                gone = true;
            }
        }
    }
    if (gone) place() else if (!moving) fitHeight();
    return moving;
}

fn paint(s: *Surface, p: Pen) void {
    var bottom: f32 = 1;
    for (shown.items) |*c| {
        const h = heightOf(c);
        var x = AROUND + c.shift.x;
        p.cv.fade = @min(c.age / 0.12, 1);
        if (c.leaving) |t| {
            const k = @min(t / LEAVE, 1);
            x = AROUND + k * k * 140;
            p.cv.fade = 1 - k;
        }

        const y = DROP + c.y.x;
        p.shadow(.{ .x = x, .y = y, .w = WIDTH, .h = h }, 8, 18, 0.45);
        cards.draw(p.at(x, y), c.m, h, .{
            .w = WIDTH,
            .time = "now",
            .left = if (c.total == FOREVER) null else @as(f32, @floatFromInt(@max(c.left, 0))) / @as(f32, @floatFromInt(c.total)),
            .open = openIt,
            .close = hide,
        });
        bottom = @max(bottom, y + h);
    }
    p.cv.fade = 1;
    s.setInput(.{ .x = AROUND, .y = DROP, .w = WIDTH, .h = @max(bottom - DROP, 1) });
}

test "a card's time stands still before it shows and while it's read" {
    var w: Stopwatch = .{};
    try std.testing.expectEqual(0, w.lap(9000, true)); // the first card
    try std.testing.expectEqual(60, w.lap(9060, false)); // the pointer came
    try std.testing.expectEqual(0, w.lap(19000, true)); // and left
    try std.testing.expectEqual(50, w.lap(19050, true));
}

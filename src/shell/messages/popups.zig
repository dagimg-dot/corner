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
const cards = @import("cards.zig");
const bar = @import("../bar.zig");

const gpa = std.heap.c_allocator;

const WIDTH: f32 = 392;
const GAP: f32 = 8;
const DROP: f32 = 6;
/// Around the cards, for the bounce.
const AROUND: f32 = 8;

const ON_SCREEN = 4;
/// More than this of one app lie in a stack, which takes one of those places.
const STACK = 3;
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
    h: Spring = .{ .x = 0, .target = 0, .pull = 289, .brake = 34, .near = 0.3 },
    /// How far back in its stack.
    depth: Spring = .amount,
    stacked: bool = false,
    /// The messages in its stack, when it's the one in front.
    total: u32 = 0,
    /// How much of its x shows.
    x: Spring = cards.appear,
    age: f32 = 0,
    /// Seconds since it started to go.
    leaving: ?f32 = null,
    left: i64,
    life: i64,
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
    cards.reflow(); // the font may be another one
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
    if (before) |b| for (shown.items, 0..) |*c, at| if (c.m == b and c.leaving == null) {
        messages.drop(b);
        c.m = m;
        c.left = time;
        c.life = time;
        // Behind others it would not be seen.
        const front = if (c.stacked) 0 else at;
        if (c.stacked) shown.insertAssumeCapacity(0, shown.orderedRemove(at));
        stayTogether(&shown.items[front]);
        return place();
    };

    var card: Card = .{ .m = m, .left = time, .life = time };
    card.shift.x = COME;
    const at = placeOf(m);
    shown.insert(gpa, at, card) catch |err| {
        messages.drop(m);
        return err;
    };

    var n: usize = 0;
    for (shown.items, 0..) |*c, i| {
        if (c.leaving != null) continue;
        // A stack is one, however much is in it.
        if (stacks(c) and inStack(c, shown.items[0..i])) continue;
        n += 1;
        if (n > ON_SCREEN) c.leaving = 0;
    }

    // Its icon took so long that there is no room left for it.
    if (shown.items[at].leaving != null) {
        _ = shown.orderedRemove(at);
        messages.drop(m);
    } else stayTogether(&shown.items[at]);
    place();
}

/// Below every newer one: a message whose icon took longer comes after them.
fn placeOf(m: *const Message) usize {
    for (shown.items, 0..) |*c, i| {
        if (c.leaving == null and !newer(c.m, m)) return i;
    }
    return shown.items.len;
}

/// Whether `a` came after `b`.
fn newer(a: *const Message, b: *const Message) bool {
    for (messages.list.items) |m| {
        if (m == b) return false;
        if (m == a) return true;
    }
    return false;
}

/// A stack goes all at once, as long after the last one came as that one stays:
/// else its count would run down before anyone had seen them.
fn stayTogether(last: *const Card) void {
    if (!stacks(last)) return;
    for (shown.items) |*o| if (o.leaving == null and cards.together(last.m, o.m)) {
        o.left = last.left;
        o.life = last.life;
    };
}

/// Whether one of these is on screen and goes with `c`.
fn inStack(c: *const Card, among: []const Card) bool {
    for (among) |*o| if (o.leaving == null and cards.together(c.m, o.m)) return true;
    return false;
}

/// Whether it lies in a stack. One that did stays in it while others leave.
fn stacks(c: *const Card) bool {
    var n: usize = 0;
    for (shown.items) |*o| if (o.leaving == null and cards.together(c.m, o.m)) {
        if (o.stacked) return true;
        n += 1;
    };
    return n > STACK;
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
    place();
}

/// Only takes it off the screen: it stays in the list. The card in front of a
/// stack takes all of it along.
fn hide(id: usize) void {
    const front = for (shown.items) |*c| {
        if (c.m.id == id and c.leaving == null) break c.*;
    } else return;
    for (shown.items) |*c| {
        if (c.leaving == null and (c.m.id == id or (front.total > 0 and cards.together(front.m, c.m)))) c.leaving = 0;
    }
    place();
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

/// For the edge of a card behind.
fn behind(_: usize) void {}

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
        if (c.leaving == null and c.life != FOREVER) break true;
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
        if (c.leaving != null or c.life == FOREVER) continue;
        c.left -= passed;
        if (c.left <= 0) {
            c.leaving = 0;
            changed = true;
        }
    }

    if (changed or ms - last_strip >= STRIP_MS) {
        last_strip = ms;
        if (changed) place() else on.draw();
    }
    return @max(last_strip + STRIP_MS - ms, 1);
}

// ---- drawing ----

/// Tells every card where it belongs, and makes room for them.
fn place() void {
    if (!is_open) return;

    var y: f32 = 0;
    for (shown.items, 0..) |*c, i| {
        // One that leaves a stack stays where it is while the others close up.
        if (c.leaving != null and c.stacked) continue;
        if (c.leaving != null or !stacks(c)) {
            c.y.target = y;
            c.h.target = heightOf(c);
            c.depth.target = 0;
            c.total = 0;
            y += c.h.target + GAP;
            continue;
        }
        if (inStack(c, shown.items[0..i])) continue; // placed with the one in front

        const front = heightOf(c);
        var at: usize = 0;
        var total: u32 = 0;
        for (shown.items[i..]) |*o| if (o.leaving == null and cards.together(c.m, o.m)) {
            o.stacked = true;
            o.y.target = y + cards.peek(at);
            o.h.target = front;
            o.depth.target = @floatFromInt(@min(at, 3));
            o.total = 0;
            total +|= o.m.count;
            at += 1;
        };
        c.total = if (at > 1) total else 0;
        y += front + cards.peek(at - 1) + GAP;
    }

    for (shown.items) |*c| if (c.age == 0) {
        for ([_]*Spring{ &c.y, &c.h, &c.depth }) |v| v.jump(v.target);
    };

    fitHeight();
    on.draw();
}

/// As tall as the cards need, where they are now and where they're going.
fn fitHeight() void {
    var bottom: f32 = 0;
    for (shown.items) |*c| bottom = @max(bottom, @max(c.y.x, c.y.target) + @max(c.h.x, c.h.target));

    const want: u32 = @intFromFloat(@ceil(DROP + bottom + AROUND));
    if (want == height) return;
    height = want;
    on.resize(@intFromFloat(WIDTH + 2 * AROUND), want);
}

fn heightOf(c: *const Card) f32 {
    return cards.height(c.m, WIDTH, on.scale(), c.life != FOREVER);
}

fn step(_: *Surface, dt: f32) bool {
    var moving = false;
    var gone = false;
    var i = shown.items.len;
    while (i > 0) {
        i -= 1;
        const c = &shown.items[i];
        c.age += dt;
        for ([_]*Spring{ &c.y, &c.shift, &c.h, &c.depth, &c.x }) |v| {
            if (v.step(dt)) moving = true;
        }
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
    // Those behind others first, then the oldest: a card lies on all of these.
    for ([_]bool{ true, false }) |back| {
        var i = shown.items.len;
        while (i > 0) {
            i -= 1;
            const c = &shown.items[i];
            if (c.depth.x >= 3 or (c.depth.target > 0) != back) continue;

            var x = AROUND + c.shift.x;
            p.cv.fade = @min(c.age / 0.12, 1);
            if (c.leaving) |t| {
                const k = @min(t / LEAVE, 1);
                // One behind only fades: sliding would pull it out of the stack.
                if (c.depth.target == 0) x = AROUND + k * k * 140;
                p.cv.fade = 1 - k;
            }

            const y = p.snap(DROP + c.y.x);
            const h = p.snap(DROP + c.y.x + c.h.x) - y;
            const at = p.at(x, y);
            c.x.target = if (c.leaving == null and c.depth.target == 0 and cards.pointed(at, WIDTH, h)) 1 else 0;
            var buf: [24]u8 = undefined;
            cards.draw(at, c.m, h, .{
                .w = WIDTH,
                .time = cards.when(c.m.at, libc.time(null), &buf),
                .x = c.x.x,
                .left = if (c.life == FOREVER) null else @as(f32, @floatFromInt(@max(c.left, 0))) / @as(f32, @floatFromInt(c.life)),
                .depth = c.depth.x,
                .total = c.total,
                .closed = 1,
                .open = if (c.depth.target == 0) openIt else behind,
                .close = hide,
            });
            bottom = @max(bottom, y + h);
        }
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

test "a message whose icon took longer comes below the newer ones" {
    var m: [4]Message = undefined;
    for (&m, 0..) |*each, i| each.* = .{ .arena = undefined, .id = @intCast(i) };
    defer messages.list.clearAndFree(gpa);
    defer shown.clearAndFree(gpa);
    try messages.list.appendSlice(gpa, &.{ &m[3], &m[2], &m[1], &m[0] }); // newest first

    try std.testing.expectEqual(0, placeOf(&m[0]));
    for ([_]usize{ 3, 1 }) |i| try shown.append(gpa, .{ .m = &m[i], .left = 0, .life = 0 });
    try std.testing.expectEqual(1, placeOf(&m[2])); // between the two
    try std.testing.expectEqual(2, placeOf(&m[0])); // below both

    shown.items[0].leaving = 0;
    try std.testing.expectEqual(1, placeOf(&m[2])); // one on its way out doesn't count
}

test "a stack of pop-ups goes when the last to come does" {
    var m: [5]Message = undefined;
    for (&m, 0..) |*each, i| each.* = .{ .arena = undefined, .id = @intCast(i), .app = if (i < 4) "Chat" else "Mail" };
    defer shown.clearAndFree(gpa);
    for (&m, 0..) |*each, i| try shown.append(gpa, .{ .m = each, .left = @intCast(6000 - 1000 * i), .life = 6000 });

    stayTogether(&shown.items[0]);
    try std.testing.expectEqual(6000, shown.items[3].left);
    try std.testing.expectEqual(2000, shown.items[4].left); // another app's
}

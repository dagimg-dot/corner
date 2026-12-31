//! The list behind the bell. Messages of one app lie in a stack, the newest on
//! top, until a click opens it. Every card has a place of its own that springs
//! to where it belongs, so whatever changes, it goes there from where it is.
const std = @import("std");
const c = @import("platform").c;
const surface = @import("draw").surface;
const Pen = surface.Pen;
const Rect = surface.Rect;
const Spring = @import("draw").spring.Spring;
const text = @import("draw").text;
const controls = @import("ui").controls;
const logo = @import("ui").logo;
const theme = @import("draw").theme;
const messages = @import("services").messages;
const Message = messages.Message;
const cards = @import("cards.zig");
const popups = @import("popups.zig");
const panels = @import("../panels.zig");

const gpa = std.heap.c_allocator;

const WIDTH: f32 = 392;
const HEADER: f32 = 36;
const GAP: f32 = 8;
const EMPTY: f32 = 176;
/// The line over an open stack: its app, "Show less" and an x.
const TITLE: f32 = 28;
/// A removed card leaves this far to the side.
const SIDE: f32 = 56;
/// Added to the order of a card behind others: it moves under all those in front.
const BEHIND: usize = 1 << 30;

pub const panel: panels.Panel = .{ .w = WIDTH, .most = 592, .height = height, .paint = paint, .step = step, .grows = true, .opened = opened, .closed = closed, .scroll = scroll };

/// Without any bounce, at the same pace as `Spring.amount`.
const move: Spring = .{ .x = 0, .target = 0, .pull = 289, .brake = 34, .near = 0.3 };

const Card = struct {
    /// Held until the card is gone.
    m: *Message,
    y: Spring = move,
    h: Spring = move,
    /// How far back in its stack.
    depth: Spring = .amount,
    shift: Spring = move,
    shown: Spring = .amount,
    /// How much of its x shows.
    x: Spring = cards.appear,
    /// The messages in its stack, when it's the one in front.
    total: u32 = 0,
    /// Counted from the top of the list, and from behind: the higher, the sooner drawn.
    order: usize = 0,
    placed: bool = false,
    /// Its message left: it fades out, or flies into the bin.
    gone: bool = false,
    left: bool = false,
    /// The person threw it away.
    thrown: bool = false,
    flight: ?Flight = null,
};

/// On the way into the bin.
const Flight = struct {
    /// Where it was, in the panel.
    from: Rect,
    /// Seconds since it was thrown; below 0 it still waits for its turn.
    t: f32,

    const LASTS: f32 = 0.36;
    /// Between one and the next.
    const APART: f32 = 0.075;

    /// From 0 to 1, slow at first: the bin draws it in.
    fn share(f: Flight) f32 {
        const at = std.math.clamp(f.t / LASTS, 0, 1);
        return at * at;
    }

    fn rect(f: Flight) Rect {
        const at = f.share();
        const w = std.math.lerp(f.from.w, 14, at);
        const h = std.math.lerp(f.from.h, 5, at);
        const cx = std.math.lerp(f.from.x + f.from.w / 2, WIDTH - 8, at);
        const cy = std.math.lerp(f.from.y + f.from.h / 2, BIN - 6, at);
        return .{ .x = cx - w / 2, .y = cy - h / 2, .w = w, .h = h };
    }
};

const Stack = struct {
    /// Owned.
    app: []const u8,
    open: bool = false,
    y: Spring = move,
    /// Where its last card ends.
    end: f32 = 0,
    /// How much of the line over it shows.
    title: Spring = .amount,
    placed: bool = false,
};

var deck: std.ArrayList(Card) = .empty;
var stacks: std.ArrayList(Stack) = .empty;
/// How tall all of the list is.
var tall: Spring = move;
/// 1 when there's nothing to show.
var empty: Spring = .amount;
/// How far the lid of the bin is up: while the pointer is on it or cards fly in.
var lid: Spring = .amount;
/// The bin gives a little when a card lands in it.
var gulp: Spring = .{ .x = 0, .target = 0, .pull = 900, .brake = 26 };
/// The middle of the bin, and of the title.
const BIN: f32 = 12;
/// Just opened: everything is where it belongs, without moving there.
var fresh = true;
/// The whole list was thrown away: the panel closes once the last card is in the bin.
var clearing = false;
var place: controls.Scroll = .{};
/// The app whose stack was opened, while the list glides there.
var toward: ?[]const u8 = null;
var glide: Spring = move;

fn opened(_: panels.Kind) void {
    forget();
    place = .{};
    messages.reading = true;
    messages.markRead();
    popups.hideAll();
}

fn closed() void {
    messages.reading = false;
    forget();
}

/// Every stack is closed the next time.
fn forget() void {
    for (deck.items) |card| messages.drop(card.m);
    deck.clearRetainingCapacity();
    for (stacks.items) |s| gpa.free(s.app);
    stacks.clearRetainingCapacity();
    lid.jump(0);
    gulp.jump(0);
    toward = null;
    fresh = true;
    clearing = false;
}

fn scroll(amount: f32) void {
    place.by(amount);
    toward = null; // the person decides
}

// ---- where everything belongs ----

fn cardOf(m: *const Message) ?*Card {
    for (deck.items) |*card| if (card.m == m and !card.gone) return card;
    return null;
}

fn stackOf(app: []const u8) ?*Stack {
    for (stacks.items) |*s| if (std.mem.eql(u8, s.app, app)) return s;
    return null;
}

/// The card whose place `m` takes: an update, or the next of the same person.
fn replaced(m: *const Message) ?*Card {
    for (deck.items) |*card| {
        if (card.left and (card.m.id == m.id or (m.count > 1 and std.mem.eql(u8, card.m.app, m.app) and std.mem.eql(u8, card.m.title, m.title)))) return card;
    }
    return null;
}

/// Matches the cards to the messages in the list, and says where they go.
fn sync(list: []const *Message, scale: f32) void {
    for (deck.items) |*card| card.left = !card.gone and std.mem.indexOfScalar(*Message, list, card.m) == null;

    for (list) |m| {
        if (cardOf(m) != null) continue;
        messages.hold(m);

        // One that takes another's place goes on from where that one was.
        if (replaced(m)) |card| {
            messages.drop(card.m);
            card.m = m;
            card.left = false;
            continue;
        }
        var card: Card = .{ .m = m };
        if (fresh) card.shown.jump(1) else card.shown.target = 1;
        deck.append(gpa, card) catch @panic("out of memory");
    }

    var waits: f32 = 0;
    for (deck.items) |*card| if (card.left) {
        card.left = false;
        card.gone = true;
        if (card.thrown) {
            card.flight = flightOf(card, waits);
            if (card.flight == null) card.shown.jump(0) else waits += Flight.APART;
            continue;
        }
        card.order = std.math.maxInt(usize); // under all the others
        card.shown.target = 0;
        card.shift.target = SIDE;
    };

    layout(list, scale);
    if (fresh) {
        tall.jump(tall.target);
        empty.jump(empty.target);
        for (stacks.items) |*s| s.title.jump(s.title.target);
        fresh = false;
    }
    std.mem.sort(Card, deck.items, {}, higher);
}

/// Only what is in sight flies: the rest, and those behind others, just go.
fn flightOf(card: *const Card, waits: f32) ?Flight {
    const top = @max(card.y.x - place.y, 0);
    const end = @min(card.y.x + card.h.x - place.y, @min(tall.x, panel.most - HEADER));
    if (end <= top or card.depth.target > 0) return null;
    return .{ .from = .{ .x = 0, .y = HEADER + top, .w = WIDTH, .h = end - top }, .t = -waits };
}

fn flying() bool {
    for (deck.items) |card| if (card.flight != null) return true;
    return false;
}

fn higher(_: void, a: Card, b: Card) bool {
    return a.order < b.order;
}

fn layout(list: []const *Message, scale: f32) void {
    for (stacks.items) |*s| s.title.target = 0;
    var y: f32 = 0;
    var order: usize = 0;

    // Critical ones stay on top, each on its own.
    for (list) |m| if (m.critical) {
        const h = cards.height(m, WIDTH, scale, false);
        lay(m, y, h, 0, 0, &order);
        y += h + GAP;
    };

    // Then a stack for each app, in the order of their newest.
    next: for (list, 0..) |first, i| {
        if (first.critical) continue;
        for (list[0..i]) |m| if (cards.together(first, m)) continue :next;

        var n: usize = 0;
        var total: u32 = 0;
        for (list[i..]) |m| if (cards.together(first, m)) {
            n += 1;
            total +|= m.count;
        };

        const s = stackOf(first.app) orelse new: {
            const app = gpa.dupe(u8, first.app) catch @panic("out of memory");
            stacks.append(gpa, .{ .app = app }) catch @panic("out of memory");
            break :new &stacks.items[stacks.items.len - 1];
        };
        const open = s.open and n > 1;
        s.title.target = if (open) 1 else 0;
        s.y.target = y;
        if (!s.placed) s.y.jump(y);
        s.placed = true;
        if (open) y += TITLE + GAP;

        const front = cards.height(first, WIDTH, scale, false);
        var at: usize = 0;
        for (list[i..]) |m| if (cards.together(first, m)) {
            const all = if (at == 0 and n > 1) total else 0;
            if (open) {
                const h = cards.height(m, WIDTH, scale, false);
                lay(m, y, h, 0, all, &order);
                y += h + GAP;
            } else {
                // The ones behind take the front one's shape and peek out below it.
                lay(m, y + cards.peek(at), front, @min(at, 3), all, &order);
            }
            at += 1;
        };
        if (!open) y += front + cards.peek(n - 1) + GAP;
        s.end = y - GAP;
    }

    if (list.len > 0) {
        tall.target = y - GAP;
        empty.target = 0;
        clearing = false; // a new one came in the meantime: it stays open
    } else if (!clearing and !flying() and lid.x < 0.25) {
        // Not before the last one is in and the lid is down.
        tall.target = EMPTY;
        empty.target = 1;
    }

    // Just far enough to see all of the opened stack, but never past its top.
    if (toward) |app| {
        const s = stackOf(app).?;
        const room = @min(tall.target, panel.most - HEADER);
        glide.target = @min(@max(place.y, s.end - room), s.y.target);
    }
}

fn lay(m: *const Message, y: f32, h: f32, depth: usize, total: u32, order: *usize) void {
    const card = cardOf(m).?;
    card.y.target = y;
    card.h.target = h;
    card.depth.target = @floatFromInt(depth);
    card.total = total;
    card.order = order.* + if (depth > 0) BEHIND else 0;
    order.* += 1;

    if (card.placed) return;
    card.placed = true;
    for ([_]*Spring{ &card.y, &card.h, &card.depth }) |v| v.jump(v.target);
    // A new one comes down from above, in step with those that make room for it.
    if (!fresh) card.y.x -= h + GAP;
}

fn height() f32 {
    sync(messages.list.items, panels.scale());
    return HEADER + tall.x;
}

fn step(dt: f32) bool {
    var moving = tall.step(dt);
    if (empty.step(dt)) moving = true;
    if (lid.step(dt)) moving = true;
    if (gulp.step(dt)) moving = true;
    if (toward != null) {
        if (glide.step(dt)) moving = true else toward = null;
        place.y = glide.x;
    }
    for (stacks.items) |*s| for ([_]*Spring{ &s.y, &s.title }) |v| {
        if (v.step(dt)) moving = true;
    };

    var i = deck.items.len;
    while (i > 0) {
        i -= 1;
        const card = &deck.items[i];
        for ([_]*Spring{ &card.y, &card.h, &card.depth, &card.shift, &card.shown, &card.x }) |v| {
            if (v.step(dt)) moving = true;
        }
        if (card.flight) |*f| {
            moving = true;
            f.t += dt;
            if (f.t >= Flight.LASTS) {
                card.shown.jump(0);
                gulp.v += 70;
            }
        }
        if (card.gone and card.shown.x == 0) {
            messages.drop(card.m);
            _ = deck.orderedRemove(i);
        }
    }

    if (clearing and deck.items.len == 0) panels.close();
    return moving;
}

// ---- drawing ----

fn paint(p: Pen) void {
    const t = theme.now();
    // On its way out nobody reads it: one that comes now has to pop up.
    messages.reading = panels.shows(&panel);
    sync(messages.list.items, p.s);
    _ = p.write(.semibold, 16, 0, 12, "Notifications", t.on);

    // The bin and "No notifications" take each other's place. The bin comes
    // last: cards fly in behind it.
    const base = p.cv.fade;
    defer p.cv.fade = base;
    const none = std.math.clamp(empty.x, 0, 1);
    if (none > 0.5) {
        // Late, when the last card is nearly gone.
        const here = 2 * none - 1;
        p.cv.fade = base * here;
        logo.empty(p.at(0, HEADER), panel.w, EMPTY, if (messages.quiet)
            .{ .pose = .moon, .words = "Do not disturb is on", .more = "New ones wait here", .behind = t.surface }
        else
            .{ .away = std.math.clamp(4 * (1 - none), 0, 1), .words = "No notifications", .behind = t.surface });
    }
    defer if (none < 1) {
        p.cv.fade = base * (1 - none);
        paintBin(p);
    };
    p.cv.fade = base;

    const room = @min(tall.x, panel.most - HEADER);
    // The scrollbar is beside the cards, in the panel's edge.
    const q, const before = place.begin(p, .{ .x = 0, .y = HEADER, .w = panel.w + 9, .h = room }, tall.x);
    defer {
        p.unclip(before);
        p.cv.fade = base;
        for (deck.items) |*card| if (card.flight) |f| paintFlight(p, card, f);
    }

    // The lines over open stacks lie under the cards, which slide off them.
    for (stacks.items) |*s| if (s.title.x > 0) {
        p.cv.fade = base * s.title.x;
        title(q.at(0, q.snap(q.y + s.y.x) - q.y), s);
    };

    // From the bottom up, so that each card lies on the ones after it.
    const now = c.time(null);
    var i = deck.items.len;
    while (i > 0) {
        i -= 1;
        const card = &deck.items[i];
        if (card.flight != null) continue;
        // On whole pixels, so that its words don't shimmer as it moves.
        const top = q.snap(q.y + card.y.x) - q.y;
        const h = q.snap(q.y + card.y.x + card.h.x) - q.y - top;
        if (top + h <= place.y or top >= place.y + room) continue;

        // What the card in front covers isn't painted: a stack that opens has
        // many lying almost on each other.
        const covered = if (i > 0) under(card, &deck.items[i - 1]) else null;
        const whole = q.cv.clip;
        defer q.cv.clip = whole;
        if (covered) |from| _ = q.clip(.{ .x = 0, .y = from, .w = WIDTH + 9, .h = room + place.y });

        const areas = p.on.area_count;
        // One on its way out fades sooner: others are moving over it.
        p.cv.fade = base * card.shown.x * if (card.gone) card.shown.x else 1;
        const at = q.at(q.snap(card.shift.x), top);
        card.x.target = if (!card.gone and card.depth.target == 0 and cards.pointed(at, WIDTH, h)) 1 else 0;
        var buf: [24]u8 = undefined;
        cards.draw(at, card.m, h, .{
            .w = WIDTH,
            .raised = true,
            .time = cards.when(card.m.at, now, &buf),
            .x = card.x.x,
            .open = click,
            .close = remove,
            .depth = card.depth.x,
            .total = card.total,
            .closed = if (stackOf(card.m.app)) |s| 1 - s.title.x else 0,
        });
        // What is on its way out takes no clicks.
        if (card.gone) p.on.area_count = areas;
    }
}

/// Down to where `card` is hidden by `front`, the one drawn right after it;
/// null when it isn't. Up to the corners, so that it shows under those.
fn under(card: *const Card, front: *const Card) ?f32 {
    if (card.gone or front.gone or !cards.together(card.m, front.m)) return null;
    const solid = front.shown.x == 1 and front.shift.x == 0 and front.depth.x <= @min(card.depth.x, 2) and front.y.x <= card.y.x;
    return if (solid) front.y.x + front.h.x - 8 else null;
}

/// A card on its way: it gets smaller, and what it says fades.
fn paintFlight(p: Pen, card: *Card, f: Flight) void {
    const r = f.rect();
    p.box(r, @min(6, r.h / 2), cards.background(card.m, p.s));

    const says = 1.15 - 2.4 * f.share();
    if (says <= 0) return;
    const base = p.cv.fade;
    const areas = p.on.area_count;
    const before = p.clip(r);
    p.cv.fade = base * @min(says, 1);
    var buf: [24]u8 = undefined;
    // The part of the card that was in sight.
    const top = if (f.from.y > HEADER) 0 else @min(card.y.x - place.y, 0);
    cards.draw(p.at(p.snap(p.x + r.x) - p.x, p.snap(p.y + r.y + top) - p.y), card.m, card.h.x, .{
        .bare = true,
        .w = WIDTH,
        .raised = true,
        .time = cards.when(card.m.at, c.time(null), &buf),
        .x = 0,
        .open = click,
        .close = remove,
        .depth = 0,
        .total = card.total,
        .closed = if (stackOf(card.m.app)) |s| 1 - s.title.x else 0,
    });
    p.unclip(before);
    p.cv.fade = base;
    p.on.area_count = areas;
}

/// Clears the whole list.
fn paintBin(p: Pen) void {
    const t = theme.now();
    const cx = p.iconTo(.trash, 18, panel.w);
    const r: Rect = .{ .x = cx - 16, .y = BIN - 16, .w = 32, .h = 32 };
    const over = messages.list.items.len > 0 and p.hit(r, .{ .click = clear });
    if (over) p.box(r, 5, t.hover);
    lid.target = if (over or flying()) 1 else 0;

    const cy = BIN + gulp.x;
    if (lid.x < 1) p.icon(.trash, 18, cx, cy, t.on.alpha(1 - lid.x));
    if (lid.x > 0) p.icon(.trash_open, 18, cx, cy, t.on.alpha(lid.x));
}

/// The line over an open stack.
fn title(p: Pen, s: *const Stack) void {
    const t = theme.now();
    const front: usize = for (messages.list.items) |m| {
        if (!m.critical and std.mem.eql(u8, m.app, s.app)) break m.id;
    } else 0;

    // One that is closing takes no clicks.
    const areas = p.on.area_count;
    defer if (s.title.target == 0) {
        p.on.area_count = areas;
    };
    // Its x stands over those of the cards.
    const cx = WIDTH - cards.PADDING - 11;
    controls.iconButton(p, .x, 14, 22, cx, TITLE / 2, t.on, removeStack, front);
    const end = controls.wordButton(p, "Show less", 12.5, cx - 11 - 12, TITLE / 2, t.muted, showLess, front);
    _ = p.writeFit(.semibold, 13, cards.PADDING, TITLE / 2, end - cards.PADDING - 8, cards.name(s.app), t.on);
}

// ---- clicks ----

/// The stack this message is closed up in, if it is.
fn closedStack(m: *const Message) ?*Stack {
    if (m.critical) return null;
    const s = stackOf(m.app) orelse return null;
    var n: usize = 0;
    for (messages.list.items) |each| n += @intFromBool(cards.together(m, each));
    return if (!s.open and n > 1) s else null;
}

fn click(id: usize) void {
    const m = messages.byId(id) orelse return;
    if (closedStack(m)) |s| {
        s.open = true;
        toward = s.app;
        glide.jump(place.y);
        sync(messages.list.items, panels.scale()); // says how far
        return panels.draw();
    }
    messages.open(m);
    panels.close();
}

fn remove(id: usize) void {
    const m = messages.byId(id) orelse return;
    if (closedStack(m) != null) return removeStack(id);
    if (cardOf(m)) |card| card.thrown = true;
    messages.remove(m);
}

fn removeStack(id: usize) void {
    throwAway(messages.byId(id) orelse return);
}

fn showLess(id: usize) void {
    const m = messages.byId(id) orelse return;
    const s = stackOf(m.app) orelse return;
    s.open = false;
    panels.draw();
}

fn clear(_: usize) void {
    throwAway(null);
    clearing = true;
}

/// All messages in one stack with this one, or every message.
fn throwAway(like: ?*const Message) void {
    var buf: [messages.KEEP]*Message = undefined;
    var n: usize = 0;
    for (messages.list.items) |m| if (like == null or cards.together(like.?, m)) {
        if (cardOf(m)) |card| card.thrown = true;
        buf[n] = m;
        n += 1;
    };
    messages.removeAll(buf[0..n]);
}

test "one app's messages lie in a stack until it's opened, and go on from where they are" {
    text.fonts = try .init(std.heap.c_allocator);
    var a: Message = .{ .arena = undefined, .id = 1, .app = "Chat", .title = "Abel" };
    var b: Message = .{ .arena = undefined, .id = 2, .app = "Mail", .title = "Invoice" };
    var d: Message = .{ .arena = undefined, .id = 3, .app = "Chat", .title = "Sara", .count = 2 };
    var u: Message = .{ .arena = undefined, .id = 4, .app = "Mail", .title = "Disk full", .critical = true };
    var e: Message = .{ .arena = undefined, .id = 5, .app = "Chat", .title = "Abel", .count = 2 };
    defer for ([_]*Message{ &a, &b, &d, &u, &e }) |m| cards.forget(m);
    defer forget();

    // Newest first. The critical one is on top, and on its own.
    sync(&.{ &d, &b, &a, &u }, 1);
    const front = cardOf(&d).?.y.x;
    const h = cards.height(&d, WIDTH, 1, false);
    try std.testing.expectEqual(0, cardOf(&u).?.y.x);
    try std.testing.expect(front > 0);
    try std.testing.expectEqual(front + cards.peek(1), cardOf(&a).?.y.x);
    try std.testing.expectEqual(1, cardOf(&a).?.depth.x);
    try std.testing.expectEqual(3, cardOf(&d).?.total);
    try std.testing.expectEqual(front + h + cards.peek(1) + GAP, cardOf(&b).?.y.x);
    // Of a card behind, only what peeks out is painted.
    try std.testing.expectEqual(front + h - 8, under(cardOf(&a).?, cardOf(&d).?).?);
    try std.testing.expectEqual(null, under(cardOf(&b).?, cardOf(&a).?));

    // Opened, and halfway there one of them goes: no jump.
    stackOf("Chat").?.open = true;
    sync(&.{ &d, &b, &a, &u }, 1);
    _ = step(0.05);
    const at = cardOf(&a).?.y.x;
    try std.testing.expect(at > front + cards.peek(1) and at < cardOf(&a).?.y.target);
    sync(&.{ &b, &a, &u }, 1);
    try std.testing.expectEqual(at, cardOf(&a).?.y.x);
    try std.testing.expectEqual(4, deck.items.len); // it still fades
    while (step(0.01)) {}
    try std.testing.expectEqual(3, deck.items.len);
    try std.testing.expectEqual(0, stackOf("Chat").?.title.x); // one alone is just a card

    // The next of the same person takes its card; a new one comes from above.
    const was = cardOf(&a).?.y.x;
    sync(&.{ &e, &b, &u }, 1);
    try std.testing.expectEqual(was, cardOf(&e).?.y.x);
    try std.testing.expectEqual(3, deck.items.len);
    sync(&.{ &d, &e, &b, &u }, 1);
    const new = cardOf(&d).?;
    try std.testing.expectEqual(new.y.target - h - GAP, new.y.x);
}

test "a cleared list flies into the bin, one after another, before it says it's empty" {
    text.fonts = try .init(std.heap.c_allocator);
    var a: Message = .{ .arena = undefined, .id = 1, .app = "Chat", .title = "Abel" };
    var b: Message = .{ .arena = undefined, .id = 2, .app = "Mail", .title = "Invoice" };
    var d: Message = .{ .arena = undefined, .id = 3, .app = "Chat", .title = "Sara" };
    defer for ([_]*Message{ &a, &b, &d }) |m| cards.forget(m);
    defer forget();

    sync(&.{ &d, &b, &a }, 1);
    const all = tall.x;
    for (deck.items) |*card| card.thrown = true;
    sync(&.{}, 1);
    try std.testing.expectEqual(0, deck.items[0].flight.?.t);
    try std.testing.expectEqual(-Flight.APART, deck.items[1].flight.?.t);
    try std.testing.expectEqual(null, deck.items[2].flight); // the one behind
    try std.testing.expectEqual(HEADER, deck.items[0].flight.?.rect().y);

    var t: f32 = 0;
    while (t < Flight.LASTS) : (t += 0.01) {
        _ = step(0.01);
        sync(&.{}, 1);
    }
    try std.testing.expectEqual(1, deck.items.len);
    try std.testing.expectEqual(all, tall.target);

    while (step(0.01)) sync(&.{}, 1);
    try std.testing.expectEqual(0, deck.items.len);
    try std.testing.expectEqual(EMPTY, tall.x);
}

test "a cleared list closes as it is, unless a new message comes" {
    text.fonts = try .init(std.heap.c_allocator);
    var a: Message = .{ .arena = undefined, .id = 1, .app = "Chat", .title = "Abel" };
    var b: Message = .{ .arena = undefined, .id = 2, .app = "Mail", .title = "Invoice" };
    defer for ([_]*Message{ &a, &b }) |m| cards.forget(m);
    defer forget();

    sync(&.{&a}, 1);
    const all = tall.x;
    deck.items[0].thrown = true;
    clearing = true;
    sync(&.{}, 1);
    while (step(0.01)) sync(&.{}, 1);
    try std.testing.expectEqual(0, deck.items.len);
    try std.testing.expectEqual(all, tall.x); // it never says it's empty
    try std.testing.expect(clearing);

    sync(&.{&b}, 1);
    try std.testing.expect(!clearing);
}

test "the list glides to a stack that was opened, a long one only up to its top" {
    text.fonts = try .init(std.heap.c_allocator);
    const all = &messages.list;
    defer all.clearAndFree(gpa);
    var late: Message = .{ .arena = undefined, .id = 99, .app = "Late", .title = "Sara" };
    defer cards.forget(&late);
    var m: [24]Message = undefined;
    for (&m, 0..) |*each, i| {
        // Eight on their own, a stack of three, and one of thirteen.
        const app = if (i < 8) ([_][]const u8{ "a", "b", "c", "d", "e", "f", "g", "h" })[i] else if (i < 11) "Chat" else "Mail";
        each.* = .{ .arena = undefined, .id = @intCast(i + 1), .app = app, .title = "Abel" };
        try all.append(gpa, each);
    }
    defer for (&m) |*each| cards.forget(each);
    defer place = .{};
    defer forget();
    sync(all.items, 1);
    const room = panel.most - HEADER;

    click(m[8].id);
    while (step(0.01)) {}
    const chat = stackOf("Chat").?;
    try std.testing.expectEqual(chat.end - room, place.y);
    try std.testing.expect(place.y > 0 and place.y < chat.y.x);

    // In sight already: it stays where it is.
    const was = place.y;
    chat.open = false;
    click(m[8].id);
    while (step(0.01)) {}
    try std.testing.expectEqual(was, place.y);

    click(m[11].id);
    while (step(0.01)) {}
    try std.testing.expectEqual(stackOf("Mail").?.y.x, place.y);

    // Scrolling by hand on the way there stops it.
    place = .{ .most = 1000 };
    chat.open = false;
    click(m[8].id);
    for (0..10) |_| _ = step(0.01);
    scroll(-5);
    const at = place.y;
    try std.testing.expect(at > 0);
    while (step(0.01)) {}
    try std.testing.expectEqual(at, place.y);

    // So does leaving: the next time the list is at its top.
    chat.open = false;
    click(m[8].id);
    _ = step(0.01);
    closed();
    opened(.notes);
    sync(all.items, 1);
    while (step(0.01)) {}
    try std.testing.expectEqual(0, place.y);

    // A message that comes on the way there moves the stack: all of it still shows.
    click(m[8].id);
    for (0..10) |_| _ = step(0.01);
    try all.insert(gpa, 0, &late);
    sync(all.items, 1);
    while (step(0.01)) {}
    try std.testing.expectEqual(stackOf("Chat").?.end - room, place.y);
}

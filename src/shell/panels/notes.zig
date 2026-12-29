//! The list behind the bell. Messages of one app lie in a stack, the newest on
//! top, until a click opens it. Every card has a place of its own that springs
//! to where it belongs, so whatever changes, it goes there from where it is.
const std = @import("std");
const c = @import("platform").c;
const surface = @import("draw").surface;
const Pen = surface.Pen;
const Spring = @import("draw").spring.Spring;
const text = @import("draw").text;
const controls = @import("ui").controls;
const theme = @import("draw").theme;
const messages = @import("services").messages;
const Message = messages.Message;
const cards = @import("ui").cards;
const toasts = @import("../toasts.zig");
const panels = @import("../panels.zig");

const gpa = std.heap.c_allocator;

const WIDTH: f32 = 392;
const HEADER: f32 = 36;
const GAP: f32 = 8;
const EMPTY: f32 = 120;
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
    /// Its message left: it fades out.
    gone: bool = false,
    left: bool = false,
};

const Stack = struct {
    /// Owned.
    app: []const u8,
    open: bool = false,
    y: Spring = move,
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
/// Just opened: everything is where it belongs, without moving there.
var fresh = true;
var place: controls.Scroll = .{};

fn opened(_: panels.Kind) void {
    forget();
    place = .{};
    messages.reading = true;
    messages.markRead();
    toasts.hideAll();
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
    fresh = true;
}

fn scroll(amount: f32) void {
    place.by(amount);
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

    for (deck.items) |*card| if (card.left) {
        card.left = false;
        card.gone = true;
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
    }

    tall.target = if (list.len == 0) EMPTY else y - GAP;
    empty.target = if (list.len == 0) 1 else 0;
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
        if (card.gone and card.shown.x == 0) {
            messages.drop(card.m);
            _ = deck.orderedRemove(i);
        }
    }
    return moving;
}

// ---- drawing ----

fn paint(p: Pen) void {
    const t = theme.now();
    sync(messages.list.items, p.s);
    _ = p.write(.semibold, 16, 0, 12, "Notifications", t.on);

    // "Clear all" and "No notifications" take each other's place.
    const base = p.cv.fade;
    defer p.cv.fade = base;
    const none = std.math.clamp(empty.x, 0, 1);
    if (none > 0.5) {
        // Late, when the last card is nearly gone.
        p.cv.fade = base * (2 * none - 1);
        p.writeMid(.text, 14, panel.w / 2, HEADER + EMPTY / 2, "No notifications", t.muted);
    }
    if (none < 1) {
        p.cv.fade = base * (1 - none);
        _ = controls.wordButton(p, "Clear all", 13, panel.w, 12, t.on, clear, 0);
    }
    p.cv.fade = base;

    const room = @min(tall.x, panel.most - HEADER);
    // The scrollbar is beside the cards, in the panel's edge.
    const q, const before = place.begin(p, .{ .x = 0, .y = HEADER, .w = panel.w + 9, .h = room }, tall.x);
    defer p.unclip(before);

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
        return panels.draw();
    }
    messages.open(m);
    panels.close();
}

fn remove(id: usize) void {
    const m = messages.byId(id) orelse return;
    if (closedStack(m) != null) return removeStack(id);
    messages.remove(m);
}

fn removeStack(id: usize) void {
    const first = messages.byId(id) orelse return;
    // It is what the others are compared to, so it has to outlive its removal.
    messages.hold(first);
    defer messages.drop(first);
    var i: usize = 0;
    while (i < messages.list.items.len) {
        const m = messages.list.items[i];
        if (cards.together(first, m)) messages.remove(m) else i += 1;
    }
}

fn showLess(id: usize) void {
    const m = messages.byId(id) orelse return;
    const s = stackOf(m.app) orelse return;
    s.open = false;
    panels.draw();
}

fn clear(_: usize) void {
    messages.clear();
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

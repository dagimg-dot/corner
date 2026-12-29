//! The list behind the bell.
const std = @import("std");
const c = @import("platform").c;
const surface = @import("draw").surface;
const Pen = surface.Pen;
const controls = @import("ui").controls;
const theme = @import("draw").theme;
const clock = @import("services").clock;
const messages = @import("services").messages;
const cards = @import("ui").cards;
const toasts = @import("../toasts.zig");
const panels = @import("../panels.zig");

const WIDTH: f32 = 392;
const HEADER: f32 = 42;
const GAP: f32 = 6;
const EMPTY: f32 = 120;

pub const panel: panels.Panel = .{ .w = WIDTH, .most = 592, .height = height, .paint = paint, .opened = opened, .closed = closed, .scroll = scroll };

var place: controls.Scroll = .{};

fn opened(_: panels.Kind) void {
    place = .{};
    messages.reading = true;
    messages.markRead();
    toasts.hideAll();
}

fn closed() void {
    messages.reading = false;
}

fn scroll(amount: f32) void {
    place.by(amount);
}

fn listHeight(scale: f32) f32 {
    var h: f32 = 0;
    for (messages.list.items) |m| h += cards.height(m, WIDTH, scale, false) + GAP;
    return h - GAP;
}

fn height() f32 {
    return HEADER + if (messages.list.items.len == 0) EMPTY else listHeight(panels.scale());
}

fn paint(p: Pen) void {
    const t = theme.now();
    _ = p.write(.semibold, 16, 6, 16, "Notifications", t.on);
    const list = messages.list.items;
    if (list.len == 0) return p.writeMid(.text, 14, panel.w / 2, HEADER + EMPTY / 2, "No notifications", t.muted);
    _ = controls.wordButton(p, "Clear all", 13, panel.w, 16, t.on, clear, 0);

    const content = listHeight(p.s);
    const room = @min(content, panel.most - HEADER);
    // The scrollbar is beside the cards, in the panel's edge.
    const q, const before = place.begin(p, .{ .x = 0, .y = HEADER, .w = panel.w + 9, .h = room }, content);
    defer p.unclip(before);

    var y: f32 = 0;
    for (list) |m| {
        const h = cards.height(m, WIDTH, p.s, false);
        if (y + h > place.y and y < place.y + room) {
            var buf: [24]u8 = undefined;
            cards.draw(q.at(0, y), m, h, .{ .w = WIDTH, .raised = true, .time = when(m.at, c.time(null), &buf), .open = open, .close = remove });
        }
        y += h + GAP;
    }
}

/// "now", "5 min", "9:05 AM" or "Dec 28".
fn when(at: i64, now: i64, buf: []u8) []const u8 {
    if (now - at < 60) return "now";
    if (now - at < 3600) return std.fmt.bufPrint(buf, "{d} min", .{@divFloor(now - at, 60)}) catch "";
    const then: clock.Clock = .at(at);
    return if (then.day() == clock.Clock.at(now).day()) then.time(buf) else then.format("%b %-d", buf);
}

fn clear(_: usize) void {
    messages.clear();
}

fn open(id: usize) void {
    if (messages.byId(id)) |m| messages.open(m);
    panels.close();
}

fn remove(id: usize) void {
    if (messages.byId(id)) |m| messages.remove(m);
}

test "how long ago" {
    var buf: [24]u8 = undefined;
    const now = 1798545600; // around noon in any time zone near Europe and Africa
    try std.testing.expectEqualStrings("now", when(now - 59, now, &buf));
    try std.testing.expectEqualStrings("59 min", when(now - 3599, now, &buf));
    try std.testing.expectEqual(':', when(now - 3600, now, &buf)[1 + @as(usize, @intFromBool(when(now - 3600, now, &buf)[1] != ':'))]);
    try std.testing.expectEqualStrings("Dec 2", when(now - 2 * 86400, now, &buf)[0..5]);
}

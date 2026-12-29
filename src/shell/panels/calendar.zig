//! A month with both calendars in every square. Either one can lead.
const std = @import("std");
const surface = @import("draw").surface;
const Pen = surface.Pen;
const controls = @import("ui").controls;
const theme = @import("draw").theme;
const clock = @import("services").clock;
const dates = @import("services").dates;
const state = @import("platform").state;
const panels = @import("../panels.zig");

const CELL: f32 = 46;
const ROW: f32 = 42;
const WEEKDAYS: f32 = 56;
const GRID: f32 = WEEKDAYS + 18;
const CHOICE: f32 = 38;

pub const panel: panels.Panel = .{ .w = 7 * CELL, .most = GRID + 6 * ROW + 10 + CHOICE, .height = height, .paint = paint, .opened = opened };

const Leading = enum { gregorian, ethiopian };

/// Months away from this one.
var shift: i64 = 0;

/// The one that was chosen last, also before a restart.
fn leading() Leading {
    return std.meta.stringToEnum(Leading, state.get("calendar") orelse "") orelse .gregorian;
}

fn opened(_: panels.Kind) void {
    shift = 0;
}

const Month = struct {
    /// The day number of its first day.
    first: i64,
    len: i64,
    title: []const u8,
    subtitle: []const u8,

    /// Days of the week before the first one, from Monday.
    fn lead(m: Month) i64 {
        return @mod(m.first + 3, 7); // day 0 was a Thursday
    }

    fn weeks(m: Month) i64 {
        return @divFloor(m.lead() + m.len - 1, 7) + 1;
    }
};

/// The month `by` months after the one with day `today`, in the leading
/// calendar; the subtitle says where the other one is.
fn month(which: Leading, today: i64, by: i64, title: []u8, subtitle: []u8) Month {
    const now = if (which == .gregorian) dates.fromDay(today) else dates.toEthiopian(today);
    const per_year: i64 = if (which == .gregorian) 12 else 13;
    const k = now.y * per_year + now.m - 1 + by;
    const y = @divFloor(k, per_year);
    const m = @mod(k, per_year) + 1;

    const first = if (which == .gregorian) dates.toDay(y, m) else dates.fromEthiopian(y, m);
    const after = if (which == .ethiopian) dates.fromEthiopian(y, m + 1) else if (m == 12) dates.toDay(y + 1, 1) else dates.toDay(y, m + 1);

    const from = if (which == .gregorian) dates.toEthiopian(first) else dates.fromDay(first);
    const to = if (which == .gregorian) dates.toEthiopian(after - 1) else dates.fromDay(after - 1);
    const own: []const []const u8 = if (which == .gregorian) &dates.months else &dates.eth_months;
    const other: []const []const u8 = if (which == .gregorian) &dates.eth_months else &dates.months;

    var w: std.Io.Writer = .fixed(subtitle);
    if (from.m != to.m or from.y != to.y) {
        w.print("{s}", .{other[from.m - 1]}) catch {};
        if (from.y != to.y) w.print(" {d}", .{from.y}) catch {};
        w.print(" to ", .{}) catch {};
    }
    w.print("{s} {d}", .{ other[to.m - 1], to.y }) catch {};

    return .{
        .first = first,
        .len = after - first,
        .title = std.fmt.bufPrint(title, "{s} {d}", .{ own[@intCast(m - 1)], y }) catch "",
        .subtitle = w.buffered(),
    };
}

fn shownMonth(title: []u8, subtitle: []u8) Month {
    return month(leading(), clock.now.day(), shift, title, subtitle);
}

fn height() f32 {
    var a: [40]u8 = undefined;
    var b: [60]u8 = undefined;
    return GRID + @as(f32, @floatFromInt(shownMonth(&a, &b).weeks())) * ROW + 10 + CHOICE;
}

fn paint(p: Pen) void {
    const t = theme.now();
    const today = clock.now.day();
    var a: [40]u8 = undefined;
    var b: [60]u8 = undefined;
    const m = shownMonth(&a, &b);
    const first = leading();

    _ = p.write(.semibold, 17, 6, 12, m.title, t.on);
    _ = p.write(.text, 12.5, 6, 33, m.subtitle, t.secondary);
    controls.iconButton(p, .chevron_left, 18, 32, panel.w - 52, 20, t.on, turn, 0);
    controls.iconButton(p, .chevron_right, 18, 32, panel.w - 18, 20, t.on, turn, 1);

    for ([_][]const u8{ "Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun" }, 0..) |name, i| {
        p.writeMid(.text, 12, (@as(f32, @floatFromInt(i)) + 0.5) * CELL, WEEKDAYS + 6, name, t.muted);
    }

    const weeks = m.weeks();
    var i: i64 = 0;
    while (i < weeks * 7) : (i += 1) {
        const day = m.first - m.lead() + i;
        const x = @as(f32, @floatFromInt(@mod(i, 7))) * CELL;
        const y = GRID + @as(f32, @floatFromInt(@divFloor(i, 7))) * ROW;
        const is_today = day == today;
        const seen: f32 = if (day >= m.first and day < m.first + m.len) 1 else 0.38;
        if (is_today) p.box(.{ .x = x + 1, .y = y, .w = CELL - 2, .h = ROW }, 5, t.primary.alpha(seen));

        const greg = dates.fromDay(day).d;
        const eth = dates.toEthiopian(day).d;
        const big, const small = if (first == .gregorian) .{ greg, eth } else .{ eth, greg };
        var buf: [4]u8 = undefined;
        p.writeMid(.medium, 14, x + CELL / 2, y + 15, std.fmt.bufPrint(&buf, "{d}", .{big}) catch "", (if (is_today) t.on_primary else t.on).alpha(seen));
        p.writeMid(.text, 10.5, x + CELL / 2, y + 31, std.fmt.bufPrint(&buf, "{d}", .{small}) catch "", (if (is_today) t.on_primary else t.secondary).alpha(seen));
    }

    const y = GRID + @as(f32, @floatFromInt(weeks)) * ROW + 10;
    p.box(.{ .x = 0, .y = y, .w = panel.w, .h = CHOICE }, 5, t.raised);
    for ([_]Leading{ .gregorian, .ethiopian }, [_][]const u8{ "Gregorian", "Ethiopian" }, 0..) |which, name, n| {
        const w = (panel.w - 8) / 2;
        const r: surface.Rect = .{ .x = 3 + @as(f32, @floatFromInt(n)) * (w + 2), .y = y + 3, .w = w, .h = CHOICE - 6 };
        const over = p.hit(r, .{ .click = lead, .arg = n });
        if (first == which) p.box(r, 3, t.hover);
        p.writeMid(.medium, 13, r.x + w / 2, r.y + r.h / 2, name, if (first == which or over) t.on else t.muted);
    }
}

fn turn(forward: usize) void {
    shift += if (forward == 1) 1 else -1;
    panels.draw();
}

fn lead(which: usize) void {
    state.set("calendar", if (which == 0) "gregorian" else "ethiopian");
    shift = 0;
    panels.draw();
}

test "months in both calendars" {
    const today = 20816; // 2026-12-29, 20 Tahsas 2019
    var a: [40]u8 = undefined;
    var b: [60]u8 = undefined;

    const dec = month(.gregorian, today, 0, &a, &b);
    try std.testing.expectEqualStrings("December 2026", dec.title);
    try std.testing.expectEqualStrings("Hidar to Tahsas 2019", dec.subtitle);
    try std.testing.expectEqual(31, dec.len);
    try std.testing.expectEqual(1, dec.lead());
    try std.testing.expectEqual(5, dec.weeks());

    const tahsas = month(.ethiopian, today, 0, &a, &b);
    try std.testing.expectEqualStrings("Tahsas 2019", tahsas.title);
    try std.testing.expectEqualStrings("December 2026 to January 2027", tahsas.subtitle);
    try std.testing.expectEqual(30, tahsas.len);

    // Pagume before a leap year: six days, all in September.
    const pagume = month(.ethiopian, today, 9, &a, &b);
    try std.testing.expectEqualStrings("Pagume 2019", pagume.title);
    try std.testing.expectEqualStrings("September 2027", pagume.subtitle);
    try std.testing.expectEqual(6, pagume.len);

    try std.testing.expectEqualStrings("January 2027", month(.gregorian, today, 1, &a, &b).title);
}

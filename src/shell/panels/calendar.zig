//! A month with both calendars in every square. Either one can lead.
const std = @import("std");
const surface = @import("draw").surface;
const Pen = surface.Pen;
const Color = @import("draw").canvas.Color;
const Spring = @import("draw").spring.Spring;
const controls = @import("ui").controls;
const theme = @import("draw").theme;
const clock = @import("services").clock;
const dates = @import("services").dates;
const state = @import("platform").state;
const panels = @import("../panels.zig");

const CELL: f32 = 46;
const ROW: f32 = 42;
/// The middle of the first year's bar, and how far below it the other one is.
const YEARS: f32 = 58;
const YEAR: f32 = 18;
/// The year and the percentage each have this much beside the bar.
const BESIDE: f32 = 41;
const WEEKDAYS: f32 = 100;
const GRID: f32 = WEEKDAYS + 18;
/// How far a title moves while it fades.
const TITLE_WAY: f32 = 10;
/// Day 0 was a Thursday: this many days after a Monday.
const MONDAY = 3;

pub const panel: panels.Panel = .{ .w = 7 * CELL, .most = GRID + 6 * ROW + 12 + controls.CHOICES, .height = height, .paint = paint, .step = step, .grows = true, .opened = opened };

const Leading = enum { gregorian, ethiopian };

/// A month: `by` months after this one, in the calendar that leads.
const Shown = struct { which: Leading, by: i64 };
var shown: Shown = undefined;
/// The one before, while its title fades out.
var before: Shown = undefined;
/// 0 shows the title of `before`, 1 the one of `shown`.
var titles: Spring = .amount;

// The weeks are one endless strip. Turning to another month rolls it there.
/// Everything on it is counted from this Monday: counted from 1970, the last
/// bit of a movement would be lost in rounding and never end.
var monday: i64 = 0;
/// The week at the top, and how many show.
var top: Spring = .amount;
var weeks: Spring = .amount;
/// The first day of the month and the first one after it; the others are faint.
var starts: Spring = DAYS;
var ends: Spring = DAYS;
/// Only says how faint a day is, so it may stop earlier. Years away, it has to.
const DAYS: Spring = .{ .x = 0, .target = 0, .pull = 289, .brake = 34, .near = 0.02 };
/// 0 when the Gregorian number is the large one, 1 when it's the Ethiopian.
var swapped: Spring = .amount;

/// The one that was chosen last, also before a restart.
fn leading() Leading {
    return std.meta.stringToEnum(Leading, state.get("calendar") orelse "") orelse .gregorian;
}

fn opened(_: panels.Kind) void {
    shown = .{ .which = leading(), .by = 0 };
    before = shown;
    titles.jump(1);
    swapped.jump(swappedFor(shown.which));
    const today = clock.now.day();
    monday = today - @mod(today + MONDAY, 7);

    aim();
    for ([_]*Spring{ &top, &weeks, &starts, &ends }) |s| s.jump(s.target);
}

const Month = struct {
    /// The day number of its first day.
    first: i64,
    len: i64,
    title: []const u8,
    subtitle: []const u8,

    /// Days of the week before the first one, from Monday.
    fn lead(m: Month) i64 {
        return @mod(m.first + MONDAY, 7);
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

/// Where everything goes for the month that's shown.
fn aim() void {
    var a: [40]u8 = undefined;
    var b: [60]u8 = undefined;
    const m = month(shown.which, clock.now.day(), shown.by, &a, &b);

    top.target = @floatFromInt(@divFloor(m.first - monday, 7));
    weeks.target = @floatFromInt(m.weeks());
    starts.target = @floatFromInt(m.first - monday);
    ends.target = @floatFromInt(m.first - monday + m.len);
}

fn turnTo(next: Shown) void {
    // The title that fades out starts from how visible it is.
    titles.jump(panels.mixFor(panels.coming(titles.x)));
    titles.target = 1;
    before = shown;
    shown = next;

    swapped.target = swappedFor(next.which);
    aim();
    panels.draw();
}

fn swappedFor(which: Leading) f32 {
    return if (which == .ethiopian) 1 else 0;
}

fn step(dt: f32) bool {
    var moving = false;
    for ([_]*Spring{ &top, &weeks, &starts, &ends, &swapped, &titles }) |s| if (s.step(dt)) {
        moving = true;
    };
    return moving;
}

fn height() f32 {
    aim(); // the day may have changed
    return GRID + weeks.x * ROW + 12 + controls.CHOICES;
}

fn paint(p: Pen) void {
    const t = theme.now();
    paintTitles(p);
    paintYears(p);
    controls.iconButton(p, .chevron_up, 18, 32, panel.w - 1.5 * CELL, 20, t.on, turn, 0);
    controls.iconButton(p, .chevron_down, 18, 32, panel.w - 0.5 * CELL, 20, t.on, turn, 1);

    for ([_][]const u8{ "Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun" }, 0..) |name, i| {
        p.writeMid(.text, 12, (@as(f32, @floatFromInt(i)) + 0.5) * CELL, WEEKDAYS + 6, name, t.muted);
    }
    paintWeeks(p);
    controls.choices(p.at(0, GRID + weeks.x * ROW + 12), panel.w, &.{ "Gregorian", "Ethiopian" }, &.{}, swapped.x, t.raised, lead);
}

/// The month's name; a new one follows the weeks up or down.
fn paintTitles(p: Pen) void {
    const fade = p.cv.fade;
    defer p.cv.fade = fade;
    const way: f32 = if (starts.target >= starts.x) TITLE_WAY else -TITLE_WAY;

    p.cv.fade = fade * panels.going(titles.x);
    if (p.cv.fade > 0) paintTitle(p.at(0, -way * titles.x), before);
    p.cv.fade = fade * panels.coming(titles.x);
    paintTitle(p.at(0, way * (1 - titles.x)), shown);
}

fn paintTitle(p: Pen, which: Shown) void {
    const t = theme.now();
    var a: [40]u8 = undefined;
    var b: [60]u8 = undefined;
    const m = month(which.which, clock.now.day(), which.by, &a, &b);
    _ = p.write(.semibold, 17, 0, 11, m.title, t.on);
    _ = p.write(.text, 12.5, 0, 32, m.subtitle, t.secondary);
}

/// How much of a year is over at the end of a day.
const Year = struct {
    y: i64,
    share: f32,

    fn of(which: Leading, day: i64) Year {
        const y = if (which == .gregorian) dates.fromDay(day).y else dates.toEthiopian(day).y;
        const first = if (which == .gregorian) dates.toDay(y, 1) else dates.fromEthiopian(y, 1);
        const after = if (which == .gregorian) dates.toDay(y + 1, 1) else dates.fromEthiopian(y + 1, 1);
        return .{ .y = y, .share = @as(f32, @floatFromInt(day + 1 - first)) / @as(f32, @floatFromInt(after - first)) };
    }
};

/// How far this year is in both calendars, the leading one on top.
fn paintYears(p: Pen) void {
    const t = theme.now();
    const today = clock.now.day();
    const gregorian: Year = .of(.gregorian, today);
    const ethiopian: Year = .of(.ethiopian, today);

    paintYear(p.at(0, YEARS), gregorian, ethiopian, t.on);
    paintYear(p.at(0, YEARS + YEAR), ethiopian, gregorian, t.secondary);
}

/// One bar, on its way from `from` to `to` while the calendars swap. The words
/// change halfway, when they can't be seen.
fn paintYear(p: Pen, from: Year, to: Year, col: Color) void {
    const t = theme.now();
    const w = panel.w - 2 * BESIDE;
    const share = from.share + (to.share - from.share) * swapped.x;
    p.box(.{ .x = BESIDE, .y = -2, .w = w, .h = 4 }, 2, t.hover);
    p.box(.{ .x = BESIDE, .y = -2, .w = w * std.math.clamp(share, 0, 1), .h = 4 }, 2, col);

    const shows = if (swapped.x < 0.5) from else to;
    const words = t.muted.alpha(@min(@abs(2 * swapped.x - 1), 1));
    var buf: [24]u8 = undefined;
    _ = p.write(.text, 12, 0, 0, std.fmt.bufPrint(&buf, "{d}", .{shows.y}) catch "", words);
    // Rounded down: 100% is only for the last day.
    p.writeEnd(.text, 12, panel.w, 0, std.fmt.bufPrint(&buf, "{d}%", .{@as(u8, @intFromFloat(shows.share * 100))}) catch "", words);
}

/// The part of the endless strip of weeks that shows now.
fn paintWeeks(p: Pen) void {
    const t = theme.now();
    const today = clock.now.day();
    const clipped = p.clip(.{ .x = 0, .y = GRID, .w = panel.w, .h = weeks.x * ROW });
    defer p.unclip(clipped);

    // By whole pixels, so that the numbers in a square move together.
    const gone = @round(top.x * ROW * p.s) / p.s;
    var week: i64 = @intFromFloat(@floor(top.x));
    while (@as(f32, @floatFromInt(week)) < top.x + weeks.x) : (week += 1) {
        const y = GRID + @as(f32, @floatFromInt(week)) * ROW - gone;

        for (0..7) |i| {
            const day = monday + week * 7 + @as(i64, @intCast(i));
            const x = @as(f32, @floatFromInt(i)) * CELL;
            const seen = 0.38 + 0.62 * inside(day);
            const is_today = day == today;
            if (is_today) p.box(.{ .x = x + 1, .y = y, .w = CELL - 2, .h = ROW }, 5, t.primary.alpha(seen));

            const big = if (is_today) t.on_primary else t.on;
            const small = if (is_today) t.on_primary else t.secondary;
            // They pass each other side by side.
            const aside = @sin(std.math.pi * swapped.x) * 10;
            number(p, x + CELL / 2 - aside, y, dates.fromDay(day).d, 1 - swapped.x, big.alpha(seen), small.alpha(seen));
            number(p, x + CELL / 2 + aside, y, dates.toEthiopian(day).d, swapped.x, big.alpha(seen), small.alpha(seen));
        }
    }
}

/// How much `day` belongs to the month, from 0 to 1.
fn inside(day: i64) f32 {
    const d: f32 = @floatFromInt(day - monday);
    return std.math.clamp(@min(d + 1 - starts.x, ends.x - d), 0, 1);
}

/// A day's number in one calendar: `leads` is 1 for the large one on top and 0
/// for the small one below.
fn number(p: Pen, x: f32, y: f32, value: i64, leads: f32, big: Color, small: Color) void {
    var buf: [4]u8 = undefined;
    const size = @round((10.5 + 3.5 * leads) * 2) / 2; // few sizes, as each is kept
    p.writeMid(if (leads > 0.5) .medium else .text, size, x, y + 30 - 16 * leads, std.fmt.bufPrint(&buf, "{d}", .{value}) catch "", small.mix(big, leads));
}

fn turn(forward: usize) void {
    turnTo(.{ .which = shown.which, .by = shown.by + @as(i64, if (forward == 1) 1 else -1) });
}

fn lead(which: usize) void {
    const next: Leading = if (which == 0) .gregorian else .ethiopian;
    state.set("calendar", @tagName(next));
    turnTo(.{ .which = next, .by = 0 });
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

test "how much of the year is over, in both calendars" {
    const Case = struct { Leading, i64, i64, f32 };
    for ([_]Case{
        .{ .gregorian, 20816, 2026, 363.0 / 365.0 }, // 2026-12-29
        .{ .gregorian, 20818, 2026, 1 }, // its last day
        .{ .gregorian, 20819, 2027, 1.0 / 365.0 },
        .{ .ethiopian, 20816, 2019, 110.0 / 366.0 }, // 20 Tahsas, a leap year
        .{ .ethiopian, 21072, 2019, 1 }, // 6 Pagume
        .{ .ethiopian, 21073, 2020, 1.0 / 365.0 },
    }) |k| {
        const year: Year = .of(k[0], k[1]);
        try std.testing.expectEqual(k[2], year.y);
        try std.testing.expectApproxEqAbs(k[3], year.share, 0.00001);
    }
}

test "turning to any month comes to rest, with its first week on top" {
    clock.now.minute = 20816 * 24 * 60; // 2026-12-29
    clock.now.tm.gmtoff = 0;
    opened(.calendar);

    for ([_]i64{ 1, 5, -30, 200 }) |by| {
        turnTo(.{ .which = .ethiopian, .by = by });
        var n: usize = 0;
        while (step(1.0 / 120.0)) : (n += 1) try std.testing.expect(n < 400);
        try std.testing.expect(inside(monday + @as(i64, @intFromFloat(starts.x))) == 1);
        try std.testing.expect(starts.x >= top.x * 7 and starts.x < top.x * 7 + 7);
    }
}

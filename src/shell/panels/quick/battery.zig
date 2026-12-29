//! Battery details: the last day, what it's doing now, and charging it to less
//! than full.
const std = @import("std");
const c = @import("platform").c;
const config = @import("platform").config;
const Pen = @import("draw").surface.Pen;
const theme = @import("draw").theme;
const Spring = @import("draw").spring.Spring;
const controls = @import("ui").controls;
const rows = @import("ui").rows;
const clock = @import("services").clock;
const machine = @import("services").machine;
const upower = @import("services").upower;

pub const page: @import("quick.zig").Page = .{ .opened = opened, .refresh = refresh, .height = height, .paint = paint, .step = step };

const PAD = rows.PAD;
const GRAPH: f32 = 44;
/// The graph with its name above and its times below.
const CHART: f32 = rows.HEADING + GRAPH + 32;
/// The switch, with what it's doing under its name.
const SWITCH: f32 = 48;
const BUTTON: f32 = 40;

/// The button under the switch fades as the card makes room for it and takes it back.
var offer: Spring = .amount;
var ticks: u8 = 0;

fn opened() void {
    upower.failed = false;
    offer.jump(if (limiting()) 1 else 0);
    ticks = 0;
    upower.fetchHistory();
}

/// Every other second; the history changes about twice a minute.
fn refresh() void {
    ticks += 1;
    if (ticks < 15) return;
    ticks = 0;
    upower.fetchHistory();
}

/// What the switch shows: "once" is a pause of the limit, not the end of it.
fn limiting() bool {
    return upower.info.limited or upower.once != .off;
}

fn height() f32 {
    offer.target = if (limiting()) 1 else 0;
    if (!upower.found) return 0;

    const i = upower.info;
    const facts: f32 = @floatFromInt(1 + @as(u8, @intFromBool(i.health > 0)) + @intFromBool(i.cycles > 0) + @intFromBool(i.celsius > 0));
    var h = CHART + facts * rows.FACT;
    if (i.stopsAt() != null) h += 8 + SWITCH + @as(f32, if (limiting()) BUTTON else 0);
    return h;
}

fn step(dt: f32) bool {
    return offer.step(dt);
}

fn paint(p: Pen, w: f32) void {
    if (!upower.found) return;
    const i = upower.info;
    const b = machine.battery;
    var buf: [64]u8 = undefined;
    graph(p, w);

    var y = CHART;
    const doing = if (b.charging and !b.full) "Charging at" else if (b.plugged or b.full) "Battery power" else "Power used";
    y = rows.fact(p, y, w, doing, if (i.watts < 0.05) "0 W" else std.fmt.bufPrint(&buf, "{d:.1} W", .{i.watts}) catch "");
    if (i.health > 0) y = rows.fact(p, y, w, "Health", std.fmt.bufPrint(&buf, "{d:.0}% of new", .{@min(i.health, 100)}) catch "");
    if (i.cycles > 0) y = rows.fact(p, y, w, "Charge cycles", std.fmt.bufPrint(&buf, "{d}", .{i.cycles}) catch "");
    if (i.celsius > 0) y = rows.fact(p, y, w, "Temperature", std.fmt.bufPrint(&buf, "{d:.0} °C", .{i.celsius}) catch "");

    const end = i.stopsAt() orelse return;
    const t = theme.now();
    y += 8;
    const cy = y + SWITCH / 2;
    _ = p.write(.medium, 13.5, PAD, cy - 9, std.fmt.bufPrint(&buf, "Stop at {d}%", .{end}) catch "", t.on);
    controls.toggle(p, w - PAD, cy, limiting(), flip, 0);

    const note = if (upower.failed) "Couldn't change the limit" else says(upower.once, i.limited, upower.on_battery, b, i.start, end, &buf);
    _ = p.writeFit(.text, 12, PAD, cy + 9, w - 2 * PAD - controls.TOGGLE - 12, note, if (upower.failed) t.red else t.muted);
    y += SWITCH;

    if (offer.x == 0) return;
    const fade = p.cv.fade;
    p.cv.fade = fade * offer.x;
    defer p.cv.fade = fade;
    const r: @import("draw").surface.Rect = .{ .x = PAD, .y = y + 8, .w = w - 2 * PAD, .h = BUTTON - 8 };
    // Not while it fades away: a click then would turn the limit on again.
    const over = limiting() and p.hit(r, .{ .click = if (upower.once == .off) once else back });
    p.box(r, 5, if (over) t.hover.mix(t.on, 0.12) else t.hover);
    const label = if (upower.once == .off) "Charge to 100% once" else std.fmt.bufPrint(&buf, "Go back to {d}% now", .{end}) catch "";
    p.writeMid(.medium, 13, r.x + r.w / 2, r.y + r.h / 2, label, t.on);
}

/// What is happening with the limit, in plain words.
fn says(wish: upower.Once, limited: bool, unplugged: bool, b: machine.Battery, start: i32, end: u7, buf: []u8) []const u8 {
    if (wish != .off) {
        if (unplugged) return "Charges to 100% next time it's plugged in";
        return std.fmt.bufPrint(buf, "Charging to 100%, then back to {d}%", .{end}) catch "";
    }
    if (!limited) return "Off, charges to 100%";

    // Some batteries don't say where they start again.
    const again = start > 0 and start < end;
    if (!unplugged and b.charging and !b.full) return std.fmt.bufPrint(buf, "Charging, pauses at {d}%", .{end}) catch "";
    if (!unplugged and b.plugged) {
        if (again and b.percent >= start) return std.fmt.bufPrint(buf, "Paused, charges again below {d}%", .{start}) catch "";
        return "Plugged in, not charging";
    }
    if (!again) return std.fmt.bufPrint(buf, "Charging stops at {d}%", .{end}) catch "";
    return std.fmt.bufPrint(buf, "Pauses at {d}%, charges again below {d}%", .{ end, start }) catch "";
}

/// The last day in half hours, the newest on the right; charging lights up.
fn graph(p: Pen, w: f32) void {
    const t = theme.now();
    const cy = rows.heading(p, 0, "Last 24 hours") - 12;
    p.writeEnd(.text, 12, w - PAD, cy, "Charging", t.muted);
    p.box(.{ .x = w - PAD - p.width(.text, 12, "Charging") - 14, .y = cy - 4, .w = 8, .h = 8 }, 2, t.primary);

    const b = machine.battery;
    const bars = upower.day(b.percent, b.charging and !b.full);
    // From one line to the other: there is no gap after the last one.
    const gap = 1.5;
    const each = (w - 2 * PAD + gap) / @as(f32, upower.BARS);
    for (bars, 0..) |bar, n| {
        const x = PAD + @as(f32, @floatFromInt(n)) * each;
        const from = p.snap(p.x + x) - p.x;
        const wide = p.snap(p.x + x + each - gap) - p.x - from;
        // Quiet unless it was charging: the numbers below matter more. A dot
        // where the computer was off.
        const h = p.snap(@max(GRAPH * (bar.percent orelse 0) / 100, 2));
        const col = if (bar.percent == null) t.hover else if (bar.charging) t.primary else t.secondary.alpha(0.3);
        p.box(.{ .x = from, .y = rows.HEADING + GRAPH - h, .w = wide, .h = h }, 1, col);
    }
    times(p, w, rows.HEADING + GRAPH + 12);
}

/// Every sixth hour of the clock, and now.
fn times(p: Pen, w: f32, y: f32) void {
    const col = theme.now().muted;
    const now = c.time(null);
    const read: clock.Clock = .at(now);
    var at = now - (@rem(read.tm.hour, 6) * 3600 + read.tm.min * 60 + read.tm.sec);

    while (now - at < 24 * 3600) : (at -= 6 * 3600) {
        // Each starts under its hour.
        const x = PAD + (w - 2 * PAD) * (1 - @as(f32, @floatFromInt(now - at)) / (24 * 3600));
        if (x > w - PAD - 64) continue; // "Now" needs the room

        var buf: [16]u8 = undefined;
        const then: clock.Clock = .at(at);
        _ = p.write(.text, 11, x, y, then.format(if (config.now.clock_24h) "%H:%M" else "%-I %p", &buf), col);
    }
    p.writeEnd(.text, 11, w - PAD, y, "Now", col);
}

fn flip(_: usize) void {
    upower.setLimit(!limiting());
}

fn once(_: usize) void {
    upower.chargeOnce();
}

fn back(_: usize) void {
    upower.setLimit(true);
}

test "what the line under the switch says" {
    const t = std.testing;
    var buf: [64]u8 = undefined;
    const on: machine.Battery = .{ .percent = 80, .plugged = true };
    try t.expectEqualStrings("Off, charges to 100%", says(.off, false, false, on, 70, 80, &buf));
    try t.expectEqualStrings("Paused, charges again below 70%", says(.off, true, false, on, 70, 80, &buf));
    try t.expectEqualStrings("Plugged in, not charging", says(.off, true, false, .{ .percent = 60, .plugged = true }, 70, 80, &buf));
    try t.expectEqualStrings("Charging, pauses at 80%", says(.off, true, false, .{ .charging = true }, 70, 80, &buf));
    try t.expectEqualStrings("Pauses at 80%, charges again below 70%", says(.off, true, true, .{}, 70, 80, &buf));
    // Just charged to the top once, and limited again: it isn't charging towards 80%.
    try t.expectEqualStrings("Pauses at 80%, charges again below 70%", says(.off, true, false, .{ .percent = 100, .charging = true, .full = true }, 70, 80, &buf));
    try t.expectEqualStrings("Charging stops at 80%", says(.off, true, true, .{}, 0, 80, &buf));
    try t.expectEqualStrings("Charges to 100% next time it's plugged in", says(.waiting, false, true, .{}, 70, 80, &buf));
    try t.expectEqualStrings("Charging to 100%, then back to 80%", says(.plugged, false, false, .{ .charging = true }, 70, 80, &buf));
}

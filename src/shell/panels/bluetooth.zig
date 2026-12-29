//! Bluetooth details: paired devices, and new ones after a search. Under
//! Nothing's earbuds, while they're connected: their battery and controls.
const std = @import("std");
const surface = @import("draw").surface;
const Pen = surface.Pen;
const Spring = @import("draw").spring.Spring;
const theme = @import("draw").theme;
const controls = @import("ui").controls;
const rows = @import("ui").rows;
const bluetooth = @import("services").bluetooth;
const earbuds = @import("services").earbuds;
const panels = @import("../panels.zig");

pub const page: @import("quick.zig").Page = .{ .opened = opened, .refresh = refresh, .height = height, .paint = paint, .step = step, .left = left };

/// What can be under the earbuds. Each comes and goes by itself.
const Line = enum { left, right, case, noise, strength, delay };
var shows: [6]Spring = @splat(.amount);
/// Which words are lit, on their way from one to another.
var mode_at: Spring = .amount;
var strength_at: Spring = .amount;
/// What they last answered, so it can still be read while it folds away.
var said: earbuds.State = .{};
/// The address of the row all that is under.
var under_buf: [17]u8 = undefined;
var under: []const u8 = "";

const BATTERY: f32 = 34;
const CHOICE: f32 = controls.CHOICES + 6;
const DELAY: f32 = 34;
/// Lines up with the device's name.
const INSET: f32 = 38;

const STRENGTHS = [_]earbuds.Strength{ .low, .mid, .high, .adaptive };

fn opened() void {
    bluetooth.failed = "";
    earbuds.changed = answered;
    earbuds.open();
    bluetooth.refresh();
}

fn refresh() void {
    bluetooth.refresh();
    earbuds.tick();
}

fn left() void {
    earbuds.close();
    for (&shows) |*s| s.jump(0);
    said = .{};
}

/// The earbuds said something new, or are gone.
fn answered() void {
    const s = earbuds.state;
    const strengths = if (s.noise) |n| n.mode == .cancelling and n.strength != null else false;
    const has = [_]bool{ s.battery[0] != null, s.battery[1] != null, s.battery[2] != null, s.noise != null, strengths, s.low_latency != null };
    for (&shows, has) |*to, h| to.target = @floatFromInt(@intFromBool(h));

    if (!std.meta.eql(s, .{})) under = std.fmt.bufPrint(&under_buf, "{s}", .{earbuds.address}) catch "";
    for (&said.battery, s.battery) |*to, part| if (part != null) {
        to.* = part;
    };
    if (s.noise) |n| {
        said.noise = n;
        if (n.mode) |m| light(&mode_at, .noise, @backingInt(m));
        if (n.strength) |x| if (std.mem.indexOfScalar(earbuds.Strength, &STRENGTHS, x)) |i| light(&strength_at, .strength, i);
    }
    if (s.low_latency != null) said.low_latency = s.low_latency;
    panels.draw();
}

/// Lights word `i` of a line: at once when the line isn't there yet.
fn light(at: *Spring, line: Line, i: usize) void {
    at.target = @floatFromInt(i);
    if (shown(line) == 0) at.jump(at.target);
}

fn step(dt: f32) bool {
    var moving = mode_at.step(dt);
    if (strength_at.step(dt)) moving = true;
    for (&shows) |*s| if (s.step(dt)) {
        moving = true;
    };
    return moving;
}

fn shown(line: Line) f32 {
    return shows[@backingInt(line)].x;
}

fn going(line: Line) f32 {
    return shows[@backingInt(line)].target;
}

fn batteryShown() f32 {
    return @max(shown(.left), shown(.right), shown(.case));
}

/// Where the lines are going, not where they are: the card's spring is the same
/// as theirs, so the two then move together.
fn height() f32 {
    var h = @as(f32, @floatFromInt(bluetooth.devices.len + 1)) * rows.ROW;
    for (bluetooth.devices) |d| if (std.mem.eql(u8, d.address, under)) {
        const battery = @max(going(.left), going(.right), going(.case));
        h += BATTERY * battery + CHOICE * (going(.noise) + going(.strength)) + DELAY * going(.delay);
    };
    return h;
}

fn paint(p: Pen, w: f32) void {
    var y: f32 = 0;
    for (bluetooth.devices, 0..) |d, i| {
        var buf: [32]u8 = undefined;
        const failed = std.mem.eql(u8, bluetooth.failed, d.address);
        const busy = std.mem.eql(u8, bluetooth.busy, d.address);
        const theirs = std.mem.eql(u8, d.address, under);
        // Their own numbers are right below, so the one for both isn't repeated.
        const parts = theirs and batteryShown() > 0;
        const connected = if (d.battery.len > 0 and !parts) std.fmt.bufPrint(&buf, "Connected, {s}%", .{d.battery}) catch "Connected" else "Connected";
        y = rows.row(p, y, w, .{
            .icon = switch (d.kind) {
                .headphones => .headphones,
                .phone => .phone,
                .keyboard => .keyboard,
                .mouse => .mouse,
                .computer => .laptop,
                .other => .bluetooth,
            },
            .on = d.connected,
            .text = d.name,
            .detail = if (busy) (if (d.connected) "Disconnecting…" else "Connecting…") else if (failed) "Not reachable" else if (d.connected) connected else if (d.paired) "" else "New",
            .failed = failed and !busy,
            .click = clicked,
            .arg = i,
        });
        if (theirs) {
            y = fold(p, y, w, BATTERY, batteryShown(), paintBattery);
            y = fold(p, y, w, CHOICE, shown(.noise), paintNoise);
            y = fold(p, y, w, CHOICE, shown(.strength), paintStrength);
            y = fold(p, y, w, DELAY, shown(.delay), paintDelay);
        }
    }
    _ = rows.row(p, y, w, .{
        .icon = .plus,
        .text = if (!bluetooth.on) "Bluetooth is off" else if (bluetooth.searching) "Looking for devices…" else "Add a device",
        .click = if (bluetooth.on and !bluetooth.searching) search else null,
    });
}

/// A line `h` tall that's `amount` of the way there: clipped and faded to that.
/// Returns where the next one starts.
fn fold(p: Pen, y: f32, w: f32, h: f32, amount: f32, draw: *const fn (Pen, f32) void) f32 {
    if (amount < 0.01) return y;
    const fade = p.cv.fade;
    defer p.cv.fade = fade;
    const before = p.clip(.{ .x = 0, .y = y, .w = w, .h = h * amount });
    defer p.unclip(before);

    p.cv.fade = fade * amount;
    draw(p.at(INSET, y), w - INSET - 10);
    return y + h * amount;
}

/// Left, right and case side by side, each always in its own place.
fn paintBattery(p: Pen, w: f32) void {
    const t = theme.now();
    const gap = 16;
    const each = (w - 2 * gap) / 3;
    const fade = p.cv.fade;
    defer p.cv.fade = fade;

    for (said.battery, [_][]const u8{ "Left", "Right", "Case" }, 0..) |maybe, name, i| {
        const part = maybe orelse continue;
        const x = @as(f32, @floatFromInt(i)) * (each + gap);
        p.cv.fade = fade * shows[i].x;

        const end = p.write(.text, 12, x, 10, name, t.muted);
        if (part.charging) p.icon(.bolt, 12, end + 9, 10, t.secondary);
        var buf: [8]u8 = undefined;
        p.writeEnd(.text, 12, x + each, 10, std.fmt.bufPrint(&buf, "{d}%", .{part.percent}) catch "", t.on);

        p.box(.{ .x = x, .y = 21, .w = each, .h = 3 }, 1.5, t.hover);
        p.box(.{ .x = x, .y = 21, .w = each * @as(f32, @floatFromInt(part.percent)) / 100, .h = 3 }, 1.5, if (part.charging) t.secondary else t.muted);
    }
}

fn paintNoise(p: Pen, w: f32) void {
    const noise = said.noise orelse return;
    const chosen: ?f32 = if (noise.mode != null) mode_at.x else null;
    controls.choices(p, w, &.{ "Off", "Transparency", "Noise cancelling" }, chosen, theme.now().surface, chooseMode);
}

/// How strongly it cancels: quieter than the row above, without its box.
fn paintStrength(p: Pen, w: f32) void {
    const noise = said.noise orelse return;
    if (noise.strength == null) return;
    controls.choices(p, w, &.{ "Low", "Mid", "High", "Adaptive" }, strength_at.x, theme.now().surface.alpha(0), chooseStrength);
}

fn paintDelay(p: Pen, w: f32) void {
    const on = said.low_latency orelse return;
    _ = p.write(.text, 13, 0, 14, "Low delay for games", theme.now().on);
    controls.toggle(p, w, 14, on, toggleDelay, 0);
}

fn clicked(i: usize) void {
    if (i < bluetooth.devices.len) bluetooth.toggle(bluetooth.devices[i]);
}

fn search(_: usize) void {
    bluetooth.search();
}

fn chooseMode(i: usize) void {
    earbuds.setMode(@fromBackingInt(@intCast(i)));
}

fn chooseStrength(i: usize) void {
    if (i < STRENGTHS.len) earbuds.setStrength(STRENGTHS[i]);
}

fn toggleDelay(_: usize) void {
    earbuds.setLowLatency(!(earbuds.state.low_latency orelse return));
}

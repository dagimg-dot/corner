//! Bluetooth details: paired devices, and new ones after a search. Under
//! Nothing's earbuds, while they're connected: their battery and controls.
const std = @import("std");
const surface = @import("draw").surface;
const Pen = surface.Pen;
const Spring = @import("draw").spring.Spring;
const theme = @import("draw").theme;
const Icon = @import("draw").text.Icon;
const controls = @import("ui").controls;
const logo = @import("ui").logo;
const rows = @import("ui").rows;
const bluetooth = @import("services").bluetooth;
const earbuds = @import("services").earbuds;
const panels = @import("../../panels.zig");

pub const page: @import("quick.zig").Page = .{ .opened = opened, .refresh = refresh, .height = height, .paint = paint, .step = step, .left = left };

/// What can be under the earbuds. Each comes and goes by itself.
const Line = enum { left, right, case, noise, strength, delay };
var shows: [6]Spring = @splat(.amount);
/// Which words are lit, on their way from one to another.
var mode_at: Spring = .amount;
var strength_at: Spring = .amount;
var plugs: rows.Plugs = .{};
/// What they last answered, so it can still be read while it folds away.
var said: earbuds.State = .{};
/// The address of the row all that is under.
var under_buf: [17]u8 = undefined;
var under: []const u8 = "";

const PAD = rows.PAD;
/// While it's off.
const EMPTY: f32 = 176;
const BATTERY: f32 = 120;
const NOISE: f32 = controls.TALL_CHOICES + 8;
const LINE: f32 = 36;
/// Between the controls and the next device.
const AFTER: f32 = 8;

const STRENGTHS = [_]earbuds.Strength{ .low, .mid, .high, .adaptive };
/// They told us they can adapt. The Buds 2a have the byte for it but not the
/// thing itself, so it isn't offered before that.
var adapts = false;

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
    plugs = .{};
    said = .{};
    adapts = false;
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
        if (n.strength == .adaptive) adapts = true;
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
    if (plugs.step(dt)) moving = true;
    if (bluetooth.searching and logo.look(dt)) moving = true;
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
    if (!bluetooth.on) return EMPTY;
    var h = @as(f32, @floatFromInt(bluetooth.devices.len + 1)) * rows.ROW;
    for (bluetooth.devices) |d| if (std.mem.eql(u8, d.address, under)) {
        const battery = @max(going(.left), going(.right), going(.case));
        h += BATTERY * battery + NOISE * going(.noise) + LINE * (going(.strength) + going(.delay)) + AFTER * @max(battery, going(.noise));
    };
    return h;
}

fn turnOn(_: usize) void {
    bluetooth.turn(true);
}

fn paint(p: Pen, w: f32) void {
    if (!bluetooth.on) return logo.empty(p, w, EMPTY, .{ .pose = .off, .words = "Bluetooth is off", .turn_on = turnOn, .behind = theme.now().raised });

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
            .plug = .{ .of = &plugs, .in = d.connected, .busy = busy, .out = clicked },
            .click = if (d.connected) null else clicked,
            .arg = i,
        });
        if (theirs) {
            y = fold(p, y, w, BATTERY, batteryShown(), paintBattery);
            y = fold(p, y, w, NOISE, shown(.noise), paintNoise);
            y = fold(p, y, w, LINE, shown(.strength), paintStrength);
            y = fold(p, y, w, LINE, shown(.delay), paintDelay) + AFTER * @max(batteryShown(), shown(.noise));
        }
    }
    _ = rows.row(p, y, w, .{
        .icon = .plus,
        .looking = bluetooth.searching,
        .text = if (bluetooth.searching) "Looking for devices…" else "Add a device",
        .click = if (bluetooth.searching) null else search,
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
    draw(p.at(PAD, y), w - 2 * PAD);
    return y + h * amount;
}

/// Left, case and right side by side, each filled up as far as it's charged. The
/// case only tells while it's open: without it the two move together.
fn paintBattery(p: Pen, w: f32) void {
    const third = w / 6 * (1 + (1 - shown(.case)) * 0.5);
    paintPart(p, .left, .earbud_left, "Left", third);
    paintPart(p, .case, .earbuds_case, "Case", w / 2);
    paintPart(p, .right, .earbud_right, "Right", w - third);
}

/// How tall the drawings are, and where they stand.
const BUD: f32 = 52;
const FEET: f32 = 8 + BUD;

fn paintPart(p: Pen, which: Line, icon: Icon, name: []const u8, cx: f32) void {
    const it = said.battery[@backingInt(which)] orelse return;
    const t = theme.now();
    const fade = p.cv.fade;
    defer p.cv.fade = fade;
    p.cv.fade = fade * shown(which);

    // In its square a bud is 21.6 of 24 high, and the case 15.3.
    const size: f32 = if (which == .case) 74 else BUD / 0.9;
    const tall: f32 = if (which == .case) 74 * 15.33 / 24.0 else BUD;
    const cy = FEET - tall / 2;
    const col = if (it.charging) t.green else if (it.percent <= 15) t.red else t.on;
    p.icon(icon, size, cx, cy, t.on.alpha(0.22));

    const level = tall * @as(f32, @floatFromInt(it.percent)) / 100;
    const before = p.clip(.{ .x = cx - size / 2, .y = p.snap(p.y + FEET - level) - p.y, .w = size, .h = level + 1 });
    p.icon(icon, size, cx, cy, col);
    p.unclip(before);

    var buf: [8]u8 = undefined;
    const percent = std.fmt.bufPrint(&buf, "{d}%", .{it.percent}) catch "";
    p.writeMid(.semibold, 14, cx, FEET + 18, percent, t.on);
    if (it.charging) p.icon(.bolt, 12, cx + p.width(.semibold, 14, percent) / 2 + 8, FEET + 18, t.green);
    p.writeMid(.text, 12, cx, FEET + 36, name, t.muted);
}

fn paintNoise(p: Pen, w: f32) void {
    const noise = said.noise orelse return;
    const chosen: ?f32 = if (noise.mode != null) mode_at.x else null;
    controls.choices(p, w, &.{ "Off", "Transparency", "Cancelling" }, &.{ .noise_off, .noise_transparency, .noise_cancelling }, chosen, theme.now().surface, chooseMode);
}

fn steps() []const earbuds.Strength {
    return STRENGTHS[0..if (adapts) 4 else 3];
}

/// How strongly it cancels: a slider that only stops at its dots.
fn paintStrength(p: Pen, w: f32) void {
    const noise = said.noise orelse return;
    if (noise.strength == null) return;
    const t = theme.now();
    const cy = LINE / 2;
    _ = p.write(.text, 13, 0, cy, "Strength", t.on);

    const word = switch (steps()[@min(@as(usize, @intFromFloat(@round(@max(strength_at.target, 0)))), steps().len - 1)]) {
        .low => "Low",
        .mid => "Mid",
        .high => "High",
        .adaptive => "Adaptive",
    };
    p.writeEnd(.text, 13, w, cy, word, t.muted);

    const from: f32 = 80;
    const long = w - from - @as(f32, if (adapts) 72 else 44);
    const last: f32 = @floatFromInt(steps().len - 1);
    controls.slider(p, from, cy, long, strength_at.x / last, slideStrength, 0);
    for (0..steps().len) |i| {
        const at: f32 = @floatFromInt(i);
        if (@abs(at - strength_at.x) < 0.3) continue; // under the handle
        const x = from + surface.KNOB + at / last * (long - 2 * surface.KNOB);
        p.box(.{ .x = x - 1.5, .y = cy - 1.5, .w = 3, .h = 3 }, 1.5, if (at < strength_at.x) t.on_primary else t.muted);
    }
}

fn paintDelay(p: Pen, w: f32) void {
    const on = said.low_latency orelse return;
    _ = p.write(.text, 13, 0, LINE / 2, "Low delay for games", theme.now().on);
    controls.toggle(p, w, LINE / 2, on, toggleDelay, 0);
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

fn slideStrength(_: usize, to: f32, done: bool) void {
    const i: usize = @intFromFloat(@round(to * @as(f32, @floatFromInt(steps().len - 1))));
    strength_at.target = @floatFromInt(i);
    // Only where it's let go: the ones on the way aren't meant.
    if (done) earbuds.setStrength(steps()[i]);
    panels.draw();
}

fn toggleDelay(_: usize) void {
    earbuds.setLowLatency(!(earbuds.state.low_latency orelse return));
}

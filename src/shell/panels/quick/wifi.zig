//! Wi-Fi details: the way to the internet, the connection, the code a guest
//! joins with, and the networks in range.
const std = @import("std");
const surface = @import("draw").surface;
const Pen = surface.Pen;
const text = @import("draw").text;
const Key = @import("platform").keyboard.Key;
const theme = @import("draw").theme;
const Spring = @import("draw").spring.Spring;
const check = @import("services").check;
const logo = @import("ui").logo;
const rows = @import("ui").rows;
const network = @import("services").network;
const format = @import("platform").format;
const quick = @import("quick.zig");
const Network = network.Network;
const panels = @import("../../panels.zig");

pub const page: quick.Page = .{ .opened = opened, .refresh = refresh, .height = height, .paint = paint, .key = key, .step = step, .left = left };

const PAD = rows.PAD;
const ASK: f32 = 48;
/// The path to the internet: three stops with their names under them.
const TOP: f32 = 8;
const STOP: f32 = 44;
const PATH: f32 = TOP + STOP + 24;
const VERDICT: f32 = 40;
/// In place of the networks when there are none.
const EMPTY: f32 = 176;
/// The code that opens under the row of the network in use.
const SQUARE: f32 = 152;
const CODE: f32 = SQUARE + 16;
/// The shortest and longest a WPA password can be.
const SHORTEST = 8;
const LONGEST = 63;

/// The network whose password is being typed.
var asking_buf: [64]u8 = undefined;
var asking: []const u8 = "";
var password: [LONGEST]u8 = undefined;
var typed: usize = 0;
/// The mark was moving in the last frame.
var looking = false;
/// The question is scrolled into view when it opens: how far that is, and was
/// when it was last drawn.
var bring: Spring = .amount;
var brought: f32 = 1;

var plugs: rows.Plugs = .{};

/// The code was asked for, and how far it has opened.
var sharing = false;
var open: Spring = .amount;
/// How far the path has drawn itself: 1 at the router, 2 at the internet.
var reach: Spring = START;
const START: Spring = .{ .x = 0, .target = 2, .pull = 60, .brake = 16, .near = 0.005 };

fn opened() void {
    reach = START;
    forget();
    network.failed = "";
    network.rescan();
    check.look();
}

fn refresh() void {
    network.refresh();
    check.look();
}

/// Nothing is asked and no password is kept while the page doesn't show.
fn left() void {
    forget();
    sharing = false;
    plugs = .{};
    open.jump(0);
    network.unshare();
    check.forget();
}

fn step(dt: f32) bool {
    const moving = open.step(dt);
    const drawing = reach.step(dt);
    const scrolling = bring.step(dt);
    // Closed again: the code goes.
    if (!moving and open.x == 0 and !sharing) network.unshare();
    const plugging = plugs.step(dt);
    // Drawn once more when it ends, for the other words.
    const looked = looking;
    looking = network.looking() and logo.look(dt);
    return moving or drawing or scrolling or plugging or looking or looked;
}

/// Wipes the password that was being typed.
fn forget() void {
    std.crypto.secureZero(u8, &password);
    typed = 0;
    asking = "";
}

fn height() f32 {
    // The code came, or went with its network.
    if (network.code.side == 0) open.jump(0);
    open.target = if (sharing and network.code.side > 0) 1 else 0;

    if (nothing()) return EMPTY;
    const list = network.state.networks;
    var h: f32 = PATH + VERDICT + rows.HEADING + if (list.len == 0) EMPTY else @as(f32, @floatFromInt(list.len)) * rows.ROW;
    if (network.state.current()) |n| {
        h += 3 * rows.FACT;
        if (n.shareable) h += open.x * CODE;
    }
    if (counting()) h += rows.FACT;
    if (asked() != null) h += ASK;
    return h;
}

/// The network being asked about, if it's still in range.
fn asked() ?Network {
    if (asking.len == 0) return null;
    for (network.state.networks) |n| if (std.mem.eql(u8, n.name, asking)) return n;
    return null;
}

/// Whether there is something to count the traffic of. Until the first look
/// comes back that's the Wi-Fi in use, so the row doesn't appear late.
fn counting() bool {
    return check.seen.link != .none or (!check.seen.looked and network.state.current() != null);
}

/// No networks and no other way out either: there is no path to draw.
fn nothing() bool {
    if (network.state.networks.len > 0 or (network.state.on and network.signal != null)) return false;
    return check.seen.link == .none or check.seen.link == .wifi;
}

fn paintEmpty(p: Pen, w: f32) void {
    const behind = theme.now().raised;
    logo.empty(p, w, EMPTY, if (!network.state.on)
        .{ .pose = .off, .words = "Wi-Fi is off", .turn_on = turnOn, .behind = behind }
    else if (network.looking())
        .{ .pose = .looking, .words = "Looking for networks", .behind = behind }
    else
        .{ .pose = .far, .words = "No networks in range", .behind = behind });
}

fn turnOn(_: usize) void {
    network.turn(true);
}

fn paint(p: Pen, w: f32) void {
    if (nothing()) {
        paintRefresh(p, rows.HEADING - 12, w);
        return paintEmpty(p, w);
    }
    var buf: [80]u8 = undefined;
    const report = check.report(&check.seen, network.state.on, network.state.current() != null, &buf);
    paintPath(p.at(0, TOP), w, report);
    p.writeMid(.semibold, 13.5, w / 2, PATH + 16, report.words, theme.now().on);

    var y: f32 = PATH + VERDICT;
    const current = network.state.current();
    if (current) |n| {
        const address = network.state.address;
        y = rows.fact(p, y, w, "IP address", if (address.len > 0) address else "None yet");
        y = rows.fact(p, y, w, "Signal", std.fmt.bufPrint(&buf, "{d}%, {s}", .{ n.signal, band(n.mhz) }) catch "");
        y = rows.fact(p, y, w, "Speed", n.speed);
    }
    if (counting()) {
        var down: [16]u8 = undefined;
        var up: [16]u8 = undefined;
        const now = if (check.rate) |r| std.fmt.bufPrint(&buf, "{s} down, {s} up", .{ format.speed(&down, @floatFromInt(r[0])), format.speed(&up, @floatFromInt(r[1])) }) catch "" else "…";
        y = rows.fact(p, y, w, "Right now", now);
    }
    paintRefresh(p, y + rows.HEADING - 12, w);
    y = rows.heading(p, y, "Networks");
    if (network.state.networks.len == 0) paintEmpty(p.at(0, y), w);

    for (network.state.networks, 0..) |n, i| {
        const joining = std.mem.eql(u8, network.joining, n.name);
        const failed = std.mem.eql(u8, network.failed, n.name);
        const no_code = n.used and network.share_failed;
        y = rows.row(p, y, w, .{
            .icon = if (n.signal >= 60) .wifi else if (n.signal >= 35) .wifi_2 else if (n.signal >= 15) .wifi_1 else .wifi_0,
            .on = n.used,
            .text = n.name,
            .detail = if (no_code) "Couldn't make the code" else if (joining) "Connecting…" else if (failed) network.problem else if (n.saved.len > 0 and !n.used) "Saved" else "",
            .failed = no_code or (failed and !joining),
            .more = if (n.used and n.shareable) .{ .icon = .qr, .lit = sharing and !network.share_failed, .click = share } else null,
            .plug = .{ .of = &plugs, .in = n.used, .busy = joining, .out = leave },
            .mark = if (n.locked and n.saved.len == 0 and !n.used) .lock else null,
            .click = if (n.used) null else clicked,
            .arg = i,
        });
        if (n.used and n.shareable and open.x > 0) {
            paintCode(p.at(0, y), w);
            y += open.x * CODE;
            // A code is only of use when all of it shows.
            if (sharing and open.moving()) quick.panel.scroll(@max(p.below(p.cv.clip, y), 0));
        }
        if (asking.len > 0 and std.mem.eql(u8, asking, n.name)) {
            paintAsk(p.at(0, y), w);
            y += ASK;

            const below = p.below(p.cv.clip, y);
            if (below > 0 and brought < 1) quick.panel.scroll(below * (bring.x - brought) / (1 - brought));
            brought = bring.x;
        }
    }
}

/// At the end of the networks' heading, or in the corner when there is nothing
/// else: looks around again. The mark is in its place meanwhile, unless the
/// empty list already shows a large one.
fn paintRefresh(p: Pen, cy: f32, w: f32) void {
    if (!network.state.on) return;
    const t = theme.now();
    const right = w - PAD;

    if (network.looking()) {
        if (network.state.networks.len > 0) logo.draw(p, .looking, right - 14, cy - 7, 14, 0, t.on, t.primary, t.raised);
        return;
    }

    const cx = p.iconTo(.restart, 16, right);
    const box: surface.Rect = .{ .x = cx - 12, .y = cy - 12, .w = 24, .h = 24 };
    const over = p.hit(box, .{ .click = lookAgain });
    if (over) p.box(box, 5, t.hover);
    p.icon(.restart, 16, cx, cy, if (over) t.on else t.muted);
}

fn lookAgain(_: usize) void {
    network.rescan();
    panels.draw();
}

/// This laptop, the router and the internet, with what each leg takes. When the
/// page opens it draws itself, in the direction it goes.
fn paintPath(p: Pen, w: f32, r: check.Report) void {
    const t = theme.now();
    const cy = STOP / 2;
    const at = [3]f32{ PAD + STOP / 2, w / 2, w - PAD - STOP / 2 };
    const bad = [3]bool{ false, wrong(r.router), wrong(r.internet) };

    for ([_]check.Leg{ r.router, r.internet }, at[0..2], at[1..], 0..) |leg, from, to, i| {
        const come = std.math.clamp(reach.x - @as(f32, @floatFromInt(i)), 0, 1);
        const x = from + STOP / 2 + 8;
        const long = to - STOP / 2 - 8 - x;
        const line: surface.Rect = .{ .x = x, .y = cy - 1, .w = long, .h = 2 };
        p.box(line, 1, t.hover);

        const col = if (bad[i + 1]) t.red else t.secondary;
        if (leg.state != .unknown and come > 0) p.box(.{ .x = x, .y = line.y, .w = long * come, .h = 2 }, 1, col);

        var buf: [16]u8 = undefined;
        const words = switch (leg.state) {
            .unknown => "",
            .good, .slow => std.fmt.bufPrint(&buf, "{d} ms", .{leg.ms}) catch "",
            .patchy => "drops",
            .dead => "no answer",
        };
        p.writeMid(.medium, 12, (from + to) / 2, cy - 12, words, col.alpha(come));
    }

    const there = check.seen.way or check.seen.link != .none;
    const reached = [3]bool{ there, r.router.state != .unknown, r.internet.state != .unknown };
    for ([_]text.Icon{ .laptop, .router, .globe }, [_][]const u8{ "Laptop", "Router", "Internet" }, at, bad, reached) |icon, name, x, red, lit| {
        p.box(.{ .x = x - STOP / 2, .y = 0, .w = STOP, .h = STOP }, 5, if (red) t.red.alpha(0.16) else t.hover);
        p.icon(icon, 22, x, cy, if (red) t.red else if (lit) t.on else t.muted);
        p.writeMid(.text, 12, x, STOP + 12, name, if (red) t.red else t.muted);
    }
}

fn wrong(leg: check.Leg) bool {
    return leg.state != .good and leg.state != .unknown;
}

/// Dark squares on white in both themes: that is what every phone reads.
fn paintCode(p: Pen, w: f32) void {
    const t = theme.now();
    const code = &network.code;
    const fade = p.cv.fade;
    defer p.cv.fade = fade;
    p.cv.fade = fade * std.math.clamp(open.x, 0, 1);
    const before = p.clip(.{ .x = 0, .y = 0, .w = w, .h = open.x * CODE });
    defer p.unclip(before);

    const box: surface.Rect = .{ .x = p.snap((w - SQUARE) / 2), .y = 4, .w = SQUARE, .h = SQUARE };
    p.box(box, 5, if (theme.is_dark) t.on else t.raised);

    // Every square the same whole number of pixels, with four empty ones around.
    const side: f32 = @floatFromInt(code.side);
    const one = @floor(SQUARE * p.s / (side + 8)) / p.s;
    const x0 = @round((p.x + box.x + (SQUARE - side * one) / 2) * p.s) / p.s - p.x;
    const y0 = @round((p.y + box.y + (SQUARE - side * one) / 2) * p.s) / p.s - p.y;
    // Corner's mark in the middle: what the code repeats makes up for the squares
    // it hides. Large codes have a pattern there that phones look for.
    const hole = if (code.side < 45) (code.side * 9 / 40) | 1 else 0;
    const first = (code.side - hole) / 2;
    const ink = if (theme.is_dark) t.surface else t.on;
    if (hole > 0) {
        const at = @as(f32, @floatFromInt(first + 1)) * one;
        logo.draw(p, .here, x0 + at, y0 + at, @as(f32, @floatFromInt(hole - 2)) * one, 0, ink, theme.light.primary, ink);
    }

    for (code.dark[0 .. code.side * code.side], 0..) |dark, i| {
        if (!dark or (i % code.side -% first < hole and i / code.side -% first < hole)) continue;
        const x: f32 = @floatFromInt(i % code.side);
        const y: f32 = @floatFromInt(i / code.side);
        p.box(.{ .x = x0 + x * one, .y = y0 + y * one, .w = one, .h = one }, 0, ink);
    }
}

fn share(_: usize) void {
    if (open.target == 1) {
        sharing = false;
    } else {
        sharing = true;
        if (network.code.side == 0) network.share();
    }
    panels.draw();
}

fn paintAsk(p: Pen, w: f32) void {
    const t = theme.now();
    const field: surface.Rect = .{ .x = PAD, .y = 4, .w = w - 2 * PAD - 64, .h = 36 };
    p.box(field, 5, t.surface);
    const cy = field.y + field.h / 2;

    if (typed == 0) _ = p.write(.text, 13.5, field.x + 12, cy, "Password", t.muted);
    // As many dots as fit; the last ones matter.
    const letters = std.unicode.utf8CountCodepoints(password[0..typed]) catch typed;
    const dots = @min(letters, @as(usize, @intFromFloat((field.w - 28) / 9)));
    for (0..dots) |i| p.box(.{ .x = field.x + 12 + @as(f32, @floatFromInt(i)) * 9, .y = cy - 3, .w = 6, .h = 6 }, 3, t.on);
    p.box(.{ .x = field.x + 11 + @as(f32, @floatFromInt(dots)) * 9, .y = cy - 8, .w = 1.5, .h = 16 }, 0, t.primary);

    const join: surface.Rect = .{ .x = w - PAD - 56, .y = 4, .w = 56, .h = 36 };
    const can = typed >= SHORTEST;
    const over = can and p.hit(join, .{ .click = joinAsked });
    p.box(join, 5, if (!can) t.hover else if (over) t.primary.mix(t.on, 0.15) else t.primary);
    p.writeMid(.semibold, 13, join.x + join.w / 2, cy, "Join", if (can) t.on_primary else t.muted);
}

fn clicked(i: usize) void {
    if (i >= network.state.networks.len or network.joining.len > 0) return;
    const n = network.state.networks[i];
    if (n.saved.len > 0 or !n.locked) {
        forget();
        return network.join(n, "");
    }

    const again = std.mem.eql(u8, asking, n.name);
    forget();
    network.failed = "";
    if (!again) {
        asking = std.fmt.bufPrint(&asking_buf, "{s}", .{n.name}) catch "";
        bring.jump(0);
        bring.target = 1;
        brought = 0;
    }
    panels.draw();
}

fn leave(i: usize) void {
    if (i < network.state.networks.len) network.leave(network.state.networks[i]);
}

fn joinAsked(_: usize) void {
    const n = asked() orelse return;
    if (typed < SHORTEST) return;
    network.join(n, password[0..typed]);
    forget();
}

fn key(k: Key) bool {
    if (asked() == null) return false;
    switch (k) {
        .escape => forget(),
        .enter => joinAsked(0),
        .backspace => {
            // A whole letter, however many bytes it has.
            while (typed > 0) {
                typed -= 1;
                if (password[typed] & 0xc0 != 0x80) break;
            }
        },
        .text => |s| if (typed + s.len <= password.len) {
            @memcpy(password[typed..][0..s.len], s);
            typed += s.len;
        },
    }
    return true;
}

fn band(mhz: u32) []const u8 {
    return if (mhz >= 5925) "6 GHz" else if (mhz >= 4900) "5 GHz" else "2.4 GHz";
}

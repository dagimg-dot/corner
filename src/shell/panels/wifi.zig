//! Wi-Fi details: the connection and the networks in range.
const std = @import("std");
const surface = @import("draw").surface;
const Pen = surface.Pen;
const text = @import("draw").text;
const Key = @import("platform").keyboard.Key;
const theme = @import("draw").theme;
const rows = @import("ui").rows;
const network = @import("services").network;
const Network = network.Network;
const panels = @import("../panels.zig");

pub const page: @import("quick.zig").Page = .{ .opened = opened, .refresh = network.refresh, .height = height, .paint = paint, .key = key, .left = forget };

const ASK: f32 = 46;
/// The shortest and longest a WPA password can be.
const SHORTEST = 8;
const LONGEST = 63;

/// The network whose password is being typed.
var asking_buf: [64]u8 = undefined;
var asking: []const u8 = "";
var password: [LONGEST]u8 = undefined;
var typed: usize = 0;

fn opened() void {
    forget();
    network.failed = "";
    network.rescan();
}

/// Wipes the password that was being typed.
fn forget() void {
    std.crypto.secureZero(u8, &password);
    typed = 0;
    asking = "";
}

fn height() f32 {
    const list = network.state.networks;
    var h: f32 = @as(f32, @floatFromInt(@max(list.len, 1))) * rows.ROW;
    if (network.state.current() != null) h += 3 * rows.FACT + rows.HEADING;
    if (asked() != null) h += ASK;
    return h;
}

/// The network being asked about, if it's still in range.
fn asked() ?Network {
    if (asking.len == 0) return null;
    for (network.state.networks) |n| if (std.mem.eql(u8, n.name, asking)) return n;
    return null;
}

fn paint(p: Pen, w: f32) void {
    var y: f32 = 0;
    var buf: [48]u8 = undefined;
    if (network.state.current()) |n| {
        const address = network.state.address;
        y = rows.fact(p, y, w, "IP address", if (address.len > 0) address else "None yet");
        y = rows.fact(p, y, w, "Signal", std.fmt.bufPrint(&buf, "{d}%, {s}", .{ n.signal, band(n.mhz) }) catch "");
        y = rows.fact(p, y, w, "Speed", n.speed);
        y = rows.heading(p, y, "Networks");
    }
    if (network.state.networks.len == 0) {
        _ = p.write(.text, 13.5, 10, y + rows.ROW / 2, if (network.state.on) "No networks in range" else "Wi-Fi is off", theme.now().muted);
    }

    for (network.state.networks, 0..) |n, i| {
        const joining = std.mem.eql(u8, network.joining, n.name);
        const failed = std.mem.eql(u8, network.failed, n.name);
        y = rows.row(p, y, w, .{
            .icon = if (n.signal >= 60) .wifi else if (n.signal >= 35) .wifi_2 else if (n.signal >= 15) .wifi_1 else .wifi_0,
            .on = n.used,
            .text = n.name,
            .detail = if (joining) "Connecting…" else if (failed) network.problem else if (n.saved.len > 0 and !n.used) "Saved" else "",
            .failed = failed and !joining,
            .button = if (n.used) .{ "Disconnect", leave } else null,
            .mark = if (n.locked and n.saved.len == 0) .lock else null,
            .click = if (n.used) null else clicked,
            .arg = i,
        });
        if (asking.len > 0 and std.mem.eql(u8, asking, n.name)) {
            paintAsk(p.at(0, y), w);
            y += ASK;
        }
    }
}

fn paintAsk(p: Pen, w: f32) void {
    const t = theme.now();
    const field: surface.Rect = .{ .x = 10, .y = 6, .w = w - 20 - 62, .h = 34 };
    p.box(field, 5, t.surface);
    const cy = field.y + field.h / 2;

    if (typed == 0) _ = p.write(.text, 13.5, 22, cy, "Password", t.muted);
    // As many dots as fit; the last ones matter.
    const letters = std.unicode.utf8CountCodepoints(password[0..typed]) catch typed;
    const dots = @min(letters, @as(usize, @intFromFloat((field.w - 28) / 9)));
    for (0..dots) |i| p.box(.{ .x = 22 + @as(f32, @floatFromInt(i)) * 9, .y = cy - 3, .w = 6, .h = 6 }, 3, t.on);
    p.box(.{ .x = 21 + @as(f32, @floatFromInt(dots)) * 9, .y = cy - 8, .w = 1.5, .h = 16 }, 0, t.primary);

    const join: surface.Rect = .{ .x = w - 10 - 56, .y = 6, .w = 56, .h = 34 };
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
    if (!again) asking = std.fmt.bufPrint(&asking_buf, "{s}", .{n.name}) catch "";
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

//! Media players over MPRIS on the session bus: every org.mpris.MediaPlayer2.*
//! name is tracked, asked again when it says something changed, and the one
//! playing most recently is "the" player the shell shows and controls.
const std = @import("std");
const c = @import("platform").c;
const dbus = @import("platform").dbus;
const loop = @import("platform").loop;
const utf8 = @import("platform").utf8;

const PREFIX = "org.mpris.MediaPlayer2.";
const PATH = "/org/mpris/MediaPlayer2";
const PLAYER: [*:0]const u8 = "org.mpris.MediaPlayer2.Player";
const BUS = "org.freedesktop.DBus";

pub const Status = enum { stopped, paused, playing };

fn Str(comptime n: usize) type {
    return struct {
        buf: [n:0]u8 = @splat(0),
        len: usize = 0,

        const Self = @This();

        fn set(self: *Self, s: []const u8) void {
            self.len = utf8.whole(s, n);
            @memcpy(self.buf[0..self.len], s[0..self.len]);
            self.buf[self.len] = 0;
        }

        pub fn text(self: *const Self) []const u8 {
            return self.buf[0..self.len];
        }
    };
}

pub const Player = struct {
    name: Str(96) = .{},
    /// Its unique name on the bus: what its signals come from.
    owner: Str(32) = .{},
    status: Status = .stopped,
    title: Str(160) = .{},
    artist: Str(96) = .{},
    /// The cover: a file:// or web address.
    art: Str(512) = .{},
    track: Str(256) = .{},
    length_us: i64 = 0,
    position_us: i64 = 0,
    position_at_ms: i64 = 0,
    /// When it last started or stopped playing (or appeared): the most recent wins.
    stamp_ms: i64 = 0,

    /// How far it is, from 0 to 1; 0 for a live stream.
    pub fn share(p: *const Player) f32 {
        if (p.length_us <= 0) return 0;
        const at = @as(f64, @floatFromInt(p.positionUs())) / @as(f64, @floatFromInt(p.length_us));
        return @floatCast(std.math.clamp(at, 0, 1));
    }

    /// Where playback is now, worked out from the last report.
    pub fn positionUs(p: *const Player) i64 {
        const since = if (p.status == .playing) (c.monoMs() - p.position_at_ms) * 1000 else 0;
        const at = p.position_us + since;
        return if (p.length_us > 0) @min(at, p.length_us) else at;
    }
};

var players: [8]Player = undefined;
var count: usize = 0;

/// Called when what `current` says may be different.
pub var changed: *const fn () void = loop.nothing;

/// Needs `dbus.start`.
pub fn start() void {
    const b = dbus.session orelse return;
    // Everything a player says: PropertiesChanged and Seeked.
    _ = dbus.sd_bus_add_match(b, null, "type='signal',path='" ++ PATH ++ "'", onSignal, null);
    _ = dbus.sd_bus_add_match(b, null, "type='signal',sender='" ++ BUS ++ "',interface='" ++ BUS ++ "',member='NameOwnerChanged',arg0namespace='org.mpris.MediaPlayer2'", onOwner, null);
    _ = dbus.sd_bus_call_method_async(b, null, BUS, "/org/freedesktop/DBus", BUS, "ListNames", onNames, null, null);
}

fn onNames(m: *dbus.Message, _: ?*anyopaque, _: ?*dbus.Error) callconv(.c) c_int {
    if (dbus.sd_bus_message_enter_container(m, 'a', "s") < 0) return 1;
    var name: [*:0]const u8 = "";
    while (dbus.sd_bus_message_read(m, "s", &name) > 0) {
        if (!std.mem.startsWith(u8, std.mem.span(name), PREFIX)) continue;

        // The bus itself answers this, at once.
        var reply: ?*dbus.Message = null;
        if (dbus.sd_bus_call_method(dbus.session.?, BUS, "/org/freedesktop/DBus", BUS, "GetNameOwner", null, &reply, "s", name) < 0) continue;
        defer _ = dbus.sd_bus_message_unref(reply);
        var owner: [*:0]const u8 = "";
        if (dbus.sd_bus_message_read(reply.?, "s", &owner) > 0) add(std.mem.span(name), std.mem.span(owner));
    }
    return 1;
}

fn onOwner(m: *dbus.Message, _: ?*anyopaque, _: ?*dbus.Error) callconv(.c) c_int {
    var name: [*:0]const u8 = "";
    var old: [*:0]const u8 = "";
    var new: [*:0]const u8 = "";
    if (dbus.sd_bus_message_read(m, "sss", &name, &old, &new) <= 0) return 0;
    if (!std.mem.startsWith(u8, std.mem.span(name), PREFIX)) return 0;

    if (new[0] != 0) add(std.mem.span(name), std.mem.span(new)) else remove(std.mem.span(name));
    return 0;
}

fn onSignal(m: *dbus.Message, _: ?*anyopaque, _: ?*dbus.Error) callconv(.c) c_int {
    if (from(m)) |p| ask(p);
    return 0;
}

fn from(m: *dbus.Message) ?*Player {
    const sender = std.mem.span(dbus.sd_bus_message_get_sender(m) orelse return null);
    for (players[0..count]) |*p| if (std.mem.eql(u8, p.owner.text(), sender)) return p;
    return null;
}

fn add(name: []const u8, owner: []const u8) void {
    // playerctld repeats whichever player is active.
    if (std.mem.endsWith(u8, name, ".playerctld")) return;
    const p = for (players[0..count]) |*q| {
        if (std.mem.eql(u8, q.name.text(), name)) break q;
    } else blk: {
        if (count == players.len) return;
        count += 1;
        players[count - 1] = .{ .stamp_ms = c.monoMs() };
        break :blk &players[count - 1];
    };
    p.name.set(name);
    p.owner.set(owner);
    ask(p);
}

fn remove(name: []const u8) void {
    for (players[0..count], 0..) |*p, i| if (std.mem.eql(u8, p.name.text(), name)) {
        players[i] = players[count - 1];
        count -= 1;
        return changed();
    };
}

/// Asks a player for everything about it, without waiting for the answer.
fn ask(p: *Player) void {
    _ = dbus.sd_bus_call_method_async(dbus.session.?, null, &p.owner.buf, PATH, "org.freedesktop.DBus.Properties", "GetAll", onAnswer, null, "s", PLAYER);
}

fn onAnswer(m: *dbus.Message, _: ?*anyopaque, _: ?*dbus.Error) callconv(.c) c_int {
    const p = from(m) orelse return 1;
    const was = p.status;
    if (dbus.eachEntry(m, p, readProperty) < 0) return 1;
    stamp(p, was, c.monoMs());
    changed();
    return 1;
}

/// Also when it stops playing, so that a second press on play resumes what the
/// first one paused.
fn stamp(p: *Player, was: Status, now_ms: i64) void {
    if ((p.status == .playing) != (was == .playing)) p.stamp_ms = now_ms;
}

fn readProperty(p: *Player, m: *dbus.Message, key: []const u8) bool {
    if (std.mem.eql(u8, key, "PlaybackStatus")) {
        const s = dbus.variant(m, []const u8) orelse return false;
        p.status = if (std.mem.eql(u8, s, "Playing")) .playing else if (std.mem.eql(u8, s, "Paused")) .paused else .stopped;
    } else if (std.mem.eql(u8, key, "Position")) {
        p.position_us = dbus.variant(m, i64) orelse return false;
        p.position_at_ms = c.monoMs();
    } else if (std.mem.eql(u8, key, "Metadata")) {
        if (dbus.sd_bus_message_enter_container(m, 'v', "a{sv}") <= 0) return false;
        p.title.set("");
        p.artist.set("");
        p.art.set("");
        p.track.set("");
        p.length_us = 0;
        _ = dbus.eachEntry(m, p, readMetadata);
        _ = dbus.sd_bus_message_exit_container(m);
    } else return false;
    return true;
}

fn readMetadata(p: *Player, m: *dbus.Message, key: []const u8) bool {
    if (std.mem.eql(u8, key, "mpris:length")) {
        p.length_us = lengthOf(dbus.variant(m, i64) orelse return false);
    } else if (std.mem.eql(u8, key, "xesam:title")) {
        p.title.set(dbus.variant(m, []const u8) orelse return false);
    } else if (std.mem.eql(u8, key, "mpris:artUrl")) {
        p.art.set(dbus.variant(m, []const u8) orelse return false);
    } else if (std.mem.eql(u8, key, "mpris:trackid")) {
        p.track.set(dbus.variant(m, []const u8) orelse return false);
    } else if (std.mem.eql(u8, key, "xesam:artist")) {
        // A list; the first is enough.
        if (dbus.sd_bus_message_enter_container(m, 'v', "as") <= 0) return false;
        _ = dbus.sd_bus_message_enter_container(m, 'a', "s");
        var s: [*:0]const u8 = "";
        if (dbus.sd_bus_message_read(m, "s", &s) > 0) p.artist.set(std.mem.span(s));
        while (dbus.sd_bus_message_read(m, "s", &s) > 0) {}
        _ = dbus.sd_bus_message_exit_container(m);
        _ = dbus.sd_bus_message_exit_container(m);
    } else return false;
    return true;
}

/// 0 for a live stream: browsers say those last as long as a number can say.
fn lengthOf(us: i64) i64 {
    const longest = 1000 * 3600 * std.time.us_per_s;
    return if (us < 0 or us > longest) 0 else us;
}

/// The player to show: one that is playing, else a paused one, else a stopped
/// one. Of several, the latest to have played.
pub fn current() ?*Player {
    var best: ?*Player = null;
    for (players[0..count]) |*p| {
        const b = best orelse {
            best = p;
            continue;
        };
        const rank = @backingInt(p.status);
        const brank = @backingInt(b.status);
        if (rank > brank or (rank == brank and p.stamp_ms > b.stamp_ms)) best = p;
    }
    return best;
}

// For the buttons of the current player.
pub fn previous(_: usize) void {
    command("Previous");
}
pub fn playPause(_: usize) void {
    command("PlayPause");
}
pub fn next(_: usize) void {
    command("Next");
}
pub fn stop(_: usize) void {
    command("Stop");
}

fn command(method: [*:0]const u8) void {
    const p = current() orelse return;
    _ = dbus.sd_bus_call_method_async(dbus.session orelse return, null, &p.owner.buf, PATH, PLAYER, method, null, null, null);
}

pub fn seek(p: *Player, to_us: i64) void {
    p.position_us = to_us;
    p.position_at_ms = c.monoMs();
    _ = dbus.sd_bus_call_method_async(dbus.session orelse return, null, &p.owner.buf, PATH, PLAYER, "SetPosition", null, null, "ox", @as([*:0]const u8, &p.track.buf), to_us);
}

test "pausing one of two keeps it the current one" {
    defer count = 0;
    count = 2;
    players[0] = .{ .status = .playing, .stamp_ms = 1 };
    // Started later, and was paused by hand since.
    players[1] = .{ .status = .paused, .stamp_ms = 2 };
    try std.testing.expectEqual(&players[0], current().?);

    players[0].status = .paused;
    stamp(&players[0], .playing, 3);
    try std.testing.expectEqual(&players[0], current().?);
}

test "a live stream has no length" {
    try std.testing.expectEqual(0, lengthOf(std.math.maxInt(i64)));
    try std.testing.expectEqual(0, lengthOf(-1));
    try std.testing.expectEqual(252_000_000, lengthOf(252_000_000));
}
